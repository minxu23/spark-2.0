package dev.sparkcloud.spark2.core

import java.util.Calendar
import java.util.Locale
import kotlinx.serialization.Serializable

/**
 * After YouTube asks for a sign-in or limits this device, every episode that needs captions from it waits together,
 * each time longer. The rules are those of `YouTubePause.swift`. Times are in seconds.
 */
@Serializable
data class YouTubePause internal constructor(
    /** So many tries in a row were refused. */
    internal val times: Int,
    /** When the next try is due. */
    val until: Long,
    internal val isLimited: Boolean = false,
    /** The person wants no further try without being asked. */
    val isStopped: Boolean = false,
    /** A change of network already brought one try within this pause. */
    internal val usedEarly: Boolean = false,
) {
    internal fun holds(now: Long) = isStopped || now < until

    fun words(now: Long): String {
        val cause = if (isLimited) "YouTube 暂时限流" else "YouTube 暂时要求登录验证"
        if (isStopped) return "$cause，取字幕已停下，点「现在重试」才再试"
        if (!holds(now)) return "$cause，取字幕马上再试"
        val day = { seconds: Long -> Calendar.getInstance().apply { timeInMillis = seconds * 1000 } }
        val then = day(until)
        val tomorrow = if (then.get(Calendar.DAY_OF_YEAR) == day(now).get(Calendar.DAY_OF_YEAR)) "" else "明天"
        return cause + "，取字幕已暂停，" + tomorrow + String.format(Locale.ROOT, "%02d:%02d", then.get(Calendar.HOUR_OF_DAY), then.get(Calendar.MINUTE)) + " 再试"
    }

    internal companion object {
        val WAITS = listOf(120L, 300L, 900L, 1800L, 3600L, 7200L, 14400L)

        /** What follows a refusal. One that comes long after the last begins anew. */
        fun after(earlier: YouTubePause?, isLimited: Boolean, now: Long): YouTubePause {
            val times = if (earlier == null || now - earlier.until > 43_200) 1 else earlier.times + 1
            return YouTubePause(times, now + WAITS[minOf(times, WAITS.size) - 1], isLimited, earlier?.isStopped == true)
        }
    }
}
