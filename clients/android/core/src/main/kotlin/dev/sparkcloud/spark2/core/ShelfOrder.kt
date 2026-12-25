package dev.sparkcloud.spark2.core

import java.text.Collator
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale

enum class ShelfOrder(val title: String) {
    NEWEST("最近更新"), OLDEST("最早更新"), PUBLISHED("发表时间"), NAME("名称"), UNREAD("未读优先");

    internal val key get() = name.lowercase(Locale.ROOT)
}

/** Names go by the sounds of their characters and by the numbers in them, as in Spark 1.0. */
internal class NameOrder : Comparator<String> {
    // Without regard to case, which would otherwise decide before a number that follows.
    private val collator = Collator.getInstance(Locale.CHINA).apply { strength = Collator.SECONDARY }

    override fun compare(one: String, other: String): Int {
        var first = 0
        var second = 0
        while (first < one.length && second < other.length) {
            val (part, end) = part(one, first)
            val (match, stop) = part(other, second)
            val isNumber = part[0] in '0'..'9'
            // Numbers go before everything else, or digits of another width would stand on both sides of them, and sorting would fail.
            val result = if (isNumber != match[0] in '0'..'9') { if (isNumber) -1 else 1 } else if (isNumber) {
                val (a, b) = part.trimStart('0') to match.trimStart('0')
                if (a.length != b.length) a.length.compareTo(b.length) else a.compareTo(b)
            } else collator.compare(part, match)
            if (result != 0) return result
            first = end
            second = stop
        }
        return (one.length - first).compareTo(other.length - second)
    }

    /** Digits, or everything up to the next one. */
    private fun part(text: String, from: Int): Pair<String, Int> {
        val isNumber = text[from] in '0'..'9'
        var end = from
        while (end < text.length && text[end] in '0'..'9' == isNumber) end += 1
        return text.substring(from, end) to end
    }
}

/** The rows of one day, or of one month when it is longer ago. */
class ShelfDays private constructor(/** The same for the same day, also after a list was read again. */ val id: String, val title: String) {
    private val rows = mutableListOf<ShelfItem>()
    val items: List<ShelfItem> get() = rows

    companion object {
        /** The rows keep their order. Days of the last week stand alone and earlier ones by month. */
        fun of(items: List<ShelfItem>, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault(), moment: (ShelfItem) -> Long): List<ShelfDays> {
            val today = now.atZone(zone).toLocalDate()
            val days = linkedMapOf<String, ShelfDays>()
            for (item in items) {
                val date = Instant.ofEpochSecond(moment(item)).atZone(zone).toLocalDate()
                val isRecent = date >= today.minusDays(6)
                val id = if (isRecent) "$date" else "${date.year}-${date.monthValue}"
                days.getOrPut(id) { ShelfDays(id, if (isRecent) title(date, today) else "${date.year}年${date.monthValue}月") }.rows += item
            }
            return days.values.toList()
        }

        private fun title(date: LocalDate, today: LocalDate): String {
            val name = "${date.monthValue}月${date.dayOfMonth}日 周" + "一二三四五六日"[date.dayOfWeek.value - 1]
            return when (date) { today -> "今天，$name"; today.minusDays(1) -> "昨天，$name"; else -> name }
        }
    }
}
