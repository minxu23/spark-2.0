package dev.sparkcloud.spark2.core

import java.time.DateTimeException
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId

/**
 * Who wrote an article, when it came out and how long it lasts, as one line in its text says.
 * The line goes to a service with the text, so other devices know it as well. The rules are those of `ArticleFacts.swift`.
 */
data class ArticleFacts(val author: String? = null, /** Unix seconds. */ val published: Long? = null, val seconds: Int? = null) {
    /** What this phone writes. Empty when nothing is known. */
    internal val line get() = listOfNotNull(
        published?.let { "发表于：" + Instant.ofEpochSecond(it).atZone(ZoneId.systemDefault()).toLocalDate() },
        seconds?.let { "时长：" + duration(it) }, author?.let { "作者：" + SitePages.words(it) }).joinToString(" · ")

    companion object {
        /** Whether this phone wrote the line about the article, and not the author in it. */
        internal fun isFact(line: String) = listOf("原网页：", "发表于：", "时长：", "作者：").any(line::startsWith)

        /** Whether a line tells nothing but what the page has from it: these facts and the address of the original. */
        internal fun isKnown(line: String, facts: ArticleFacts, original: String?): Boolean {
            if (line.length > 1000) return false
            if (line.startsWith("原网页：")) return line.removePrefix("原网页：").trim().let { it == original }
            return line.split(" · ").all { part ->
                val found = FACT.matchAt(part, 0) ?: return false
                val value = part.substring(found.value.length).trim().trim('"', '\'')
                when (found.groupValues[1].lowercase()) {
                    // A name that was shortened or put in order is not the same words.
                    "作者", "author" -> value == facts.author
                    "时长" -> facts.seconds != null && seconds(value) == facts.seconds
                    else -> facts.published != null && DAY.matchEntire(value) != null && moment(value) == facts.published
                }
            }
        }

        fun duration(seconds: Int): String {
            val rest = "%02d".format(java.util.Locale.ROOT, seconds % 60)
            return if (seconds < 3600) "${seconds / 60}:$rest" else "${seconds / 3600}:${"%02d".format(java.util.Locale.ROOT, seconds / 60 % 60)}:$rest"
        }

        private val FACT = Regex("(?:- )?(作者|author|发表于|发表时间|发布时间|播出时间|published|时长)[:：]", RegexOption.IGNORE_CASE)

        /** Reads the beginning of a text of this phone, of the Mac or with a header. */
        fun of(body: String): ArticleFacts {
            var facts = ArticleFacts()
            // A line of facts is short, and a page may bring one without end.
            for (line in body.lineSequence().filter { it.isNotEmpty() }.take(20).filter { it.length <= 1000 }) for (part in line.split(" · ")) {
                val found = FACT.matchAt(part, 0) ?: continue
                val value = part.substring(found.value.length).trim().trim('"', '\'')
                when (found.groupValues[1].lowercase()) {
                    "作者", "author" -> facts = facts.copy(author = facts.author ?: name(value))
                    "时长" -> facts = facts.copy(seconds = facts.seconds ?: seconds(value))
                    else -> facts = facts.copy(published = facts.published ?: moment(value))
                }
            }
            return facts
        }

        private val WRITER = Regex("(?:^|\\s)(?:作者|撰文|文)\\s?[:：]\\s*([^\\s:：|·，,。/]{1,30}?)(?=\\s*(?:$|[|·，,/]|日期|时间|发布|发表))")
        private val WHEN = Regex("(?:^|[\\s|·，,])(?:日期|发布时间|发表时间|发布于|发表于)\\s?[:：]?\\s*(\\d{4}[-/年]\\d{1,2}[-/月]\\d{1,2})")

        /** What a page writes above its text, for one that says it nowhere else. */
        internal fun ofPage(text: String): ArticleFacts {
            val lines = text.lineSequence().filter { it.isNotBlank() }.take(8).filter { it.length <= 1000 }.map { ArticleText.plain(it).trim() }.filter { it.length <= 120 }.toList()
            return ArticleFacts(lines.firstNotNullOfOrNull { WRITER.find(it) }?.let { name(it.groupValues[1]) }, lines.firstNotNullOfOrNull { WHEN.find(it) }?.let { moment(it.groupValues[1]) }
                // A day that is still to come is not when the article came out.
                ?.takeIf { it <= Instant.now().epochSecond })
        }

        /** Null for what is no name, such as an address or a list without end. */
        fun name(text: String): String? {
            // The mark between two facts would end the name there, and what follows would pass for another fact.
            val words = text.split(Regex("[\\s\u00a0\u3000]+")).filter { it.isNotEmpty() && it != "·" }.joinToString(" ")
            return words.takeIf { it.isNotEmpty() && it.codePointCount(0, it.length) <= 80 && "://" !in it && "@" !in it && !it.startsWith("[") }
        }

        private fun seconds(text: String): Int? {
            val parts = text.split(':').map { it.trim().toIntOrNull()?.takeIf { number -> number in 0..999_999 } ?: return null }
            return if (parts.size > 3) null else parts.fold(0L) { sum, part -> sum * 60 + part }.takeIf { it in 1..Int.MAX_VALUE }?.toInt()
        }

        private val DAY = Regex("(\\d{4})[-/年](\\d{1,2})[-/月](\\d{1,2})")

        fun moment(text: String): Long? {
            val day = DAY.matchAt(text, 0) ?: return null
            try { if ('T' in text) return OffsetDateTime.parse(text).toEpochSecond() } catch (_: DateTimeException) {}
            // A day without a time is the day of the person who reads it.
            val (year, month, date) = day.groupValues.drop(1).map { it.toInt() }
            return try { LocalDate.of(year, month, date).atStartOfDay(ZoneId.systemDefault()).toEpochSecond() } catch (_: DateTimeException) { null }
        }
    }
}
