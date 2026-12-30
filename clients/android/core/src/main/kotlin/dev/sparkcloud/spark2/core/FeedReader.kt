package dev.sparkcloud.spark2.core

import java.time.DateTimeException
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** One article or episode as its feed names it. */
@kotlinx.serialization.Serializable
internal data class FeedItem(
    val title: String = "",
    val link: String = "",
    val text: String = "",
    /** False when the feed gives only the beginning, so the page itself has to be read. */
    val isWhole: Boolean = true,
    /** Unix seconds. */
    val published: Long? = null,
    val author: String = "",
    /** The mark that the feed itself gives the item. */
    val key: String = "",
    val audio: String = "",
    val video: String = "",
    /** Where the podcast offers the words of the episode. */
    val transcript: String = "",
    val seconds: Int = 0,
    /** False when the address belongs to the whole show or site and not to this item alone. */
    val hasOwnLink: Boolean = true,
    val uniqueEpisodePage: Boolean = false,
) {
    val isEpisode get() = audio.isNotEmpty() || video.isNotEmpty()
    val isShort get() = "youtube.com/shorts/" in link

    /** Stays the same as long as the feed gives the item the same mark. */
    val stamp by lazy { stamp(listOf(video, key, if (hasOwnLink) link else "", audio, title).firstOrNull { it.isNotEmpty() }.orEmpty()) }
    /** The same item under its address, for feeds that change their marks. */
    val stamps by lazy { if (link.isEmpty() || !hasOwnLink) listOf(stamp) else listOf(stamp, stamp(link)) }

    companion object { fun stamp(text: String) = fingerprint(text.toByteArray()).take(20) }
}

/** Reads RSS and Atom. What came before a mistake in the file counts. The rules are those of `FeedReader.swift`. */
internal class FeedReader private constructor(private val source: HttpUrl) : XmlText.Reader {
    class Feed(val title: String, val items: List<FeedItem>)

    private var title = ""
    private val items = mutableListOf<FeedItem>()
    private var isFeed = false
    private val path = mutableListOf<String>()
    /** How deep the open item lies. */
    private var level = 0
    private val fields = mutableMapOf<String, String>()
    private val buffer = StringBuilder()
    /** Of all texts together. */
    private var length = 0L

    private fun isField(depth: Int) = depth == 1 || depth == 2 && path[level] == "media:group"

    override fun start(name: String, attributes: Map<String, String>) {
        val low = name.lowercase()
        path += low
        if (path.size == 1) isFeed = low in listOf("rss", "feed", "rdf:rdf")
        if (level == 0) {
            buffer.clear()
            if (low == "item" || low == "entry") {
                level = path.size
                fields.clear()
            }
            return
        }
        if (!isField(path.size - level)) {
            // Atom may write its text as marks of its own instead of hiding them.
            buffer.append("<").append(low)
            for (key in if (low == "img") PICTURE else LINK) attributes[key]?.let { buffer.append(" $key=\"").append(it.replace("\"", "&quot;")).append('"') }
            buffer.append('>')
            return
        }
        buffer.clear()
        val type = attributes["type"].orEmpty().lowercase()
        when (low) {
            "link" -> attributes["href"]?.let { address ->
                val kind = attributes["rel"] ?: "alternate"
                if (kind == "alternate") keep("link", address)
                if (kind == "enclosure" && type.startsWith("audio")) keep("audio", address)
            }
            "enclosure" -> attributes["url"]?.let { if (type.startsWith("audio") || SOUND.containsMatchIn(it)) keep("audio", it) }
            // The forms with times before the others.
            "podcast:transcript" -> keep(if (listOf("vtt", "srt", "subrip", "json").any { it in type }) "timed" else "words", attributes["url"].orEmpty())
        }
    }

    override fun text(words: String) { buffer.append(words) }

    override fun end(name: String) {
        val low = name.lowercase()
        if (level == 0) {
            if (low == "title" && title.isEmpty() && path.size >= 2 && path[path.size - 2] in listOf("channel", "feed")) title = line(buffer)
        } else {
            val depth = path.size - level
            if (depth == 0) {
                finish()
                level = 0
            } else if (isField(depth)) keep(low, buffer.toString()) else buffer.append("</").append(low).append('>')
        }
        path.removeAt(path.lastIndex)
    }

    /** The first one counts. */
    private fun keep(name: String, text: String) { text.trim().let { if (it.isNotEmpty()) fields.putIfAbsent(name, it) } }

    private fun finish() {
        // Nobody writes that many. A long list of nothing would keep the phone busy at every check.
        if (items.size >= MOST_ITEMS) return
        fun first(vararg names: String) = names.firstNotNullOfOrNull { fields[it] }.orEmpty()
        val key = first("guid", "id")
        val link = address(first("link").ifEmpty { if (ArticleBlock.webAddress(key) == null) "" else key })
        val audio = address(first("audio"))
        val video = first("yt:videoid")
        val base = link.toHttpUrlOrNull() ?: source
        val long = FeedText.markdown(first("content:encoded", "content"), base)
        val short = FeedText.markdown(first("description", "summary", "media:description", "itunes:summary"), base)
        var text = if (long.length >= short.length) long else short
        // Written out as Markdown, a small file can become many times as large.
        length += text.length
        if (length > MOST) text = ""
        // Addresses of pictures are long and say nothing.
        fun size(text: String): Int {
            var size = 0
            var place = 0
            // Each end is looked for once, whatever a feed is made of.
            var close = -1
            var end = -1
            fun next(mark: Char, from: Int) = text.indexOf(mark, from).let { if (it < 0) text.length else it }
            while (place < text.length && size < 2000) {
                if (text.startsWith("![", place)) {
                    if (close < place + 2) close = next(']', place + 2)
                    if (text.startsWith("](<", close)) {
                        if (end < close + 3) end = next('>', close + 3)
                        if (text.getOrNull(end + 1) == ')') { place = end + 2; continue }
                    }
                }
                size += 1
                place += 1
            }
            return size
        }
        // A feed does not say whether it holds the whole article.
        val isWhole = audio.isNotEmpty() || video.isNotEmpty() || link.isEmpty() || !CUT.containsMatchIn(text.takeLast(80)) && (size(long) >= 800 || size(short) >= 2000)
        var name = line(first("title"))
        if (name.isEmpty() && text.isEmpty() || (link + key + audio + name).isEmpty()) return
        // Videos without a name are private, deleted or not out yet.
        if (video.isNotEmpty() && name in listOf("", "[Private video]", "[Deleted video]")) return
        name = name.ifEmpty { LocalLibrary.excerpt(text).firstPoints(60) }.ifEmpty { "未命名" }
        items += FeedItem(name, link, text, isWhole, listOf("pubdate", "published", "dc:date", "issued", "updated").firstNotNullOfOrNull { fields[it]?.let(::date) },
                          author(first("dc:creator", "author", "itunes:author")), key, audio, video, address(first("timed", "words")), seconds(first("itunes:duration")))
    }

    private fun address(text: String): String = if (text.isEmpty()) "" else
        FeedText.absolute(text, source)?.toString()?.substringBefore('#')?.takeIf { ArticleBlock.webAddress(it) != null }.orEmpty()

    companion object {
        private const val MOST = 16_000_000
        private const val MOST_ITEMS = 20_000
        private val LINK = listOf("href")
        private val PICTURE = listOf("src", "alt", "width", "height", "class")
        private val SOUND = Regex("\\.(?:mp3|m4a)(?:\\?|$)")
        private val CUT = Regex("(?:\\[?(?:…|\\.\\.\\.)\\]?|(?:[Rr]ead [Mm]ore|READ MORE|[Cc]ontinue [Rr]eading)[\\s\\p{P}\\p{S}]*|阅读全文[\\s\\p{P}\\p{S}]*|阅读更多[\\s\\p{P}\\p{S}]*)(?:\\]\\(<[^>]*>\\))?$")

        /** Null when this is no feed. */
        fun read(data: ByteArray, from: HttpUrl): Feed? {
            val reader = FeedReader(from)
            val isComplete = XmlText.read(XmlText.decoded(data) ?: return null, reader)
            if (!reader.isFeed || !isComplete && reader.items.isEmpty()) return null
            val links = reader.items.groupingBy { it.link }.eachCount()
            // Many shows name their own page for every episode, and an old one may be alone in the feed.
            // A rolling feed with one entry can expose the same show page for every episode.
            val multiplePages = reader.items.asSequence().filter { it.isEpisode && it.link.isNotBlank() }
                .map { it.link }.distinct().take(2).count() == 2
            return Feed(reader.title, reader.items.map {
                val unique = links[it.link] == 1 && it.link.toHttpUrlOrNull()?.encodedPath !in listOf(null, "", "/")
                it.copy(hasOwnLink = it.audio.isEmpty() && unique, uniqueEpisodePage = multiplePages && it.isEpisode && unique && it.link != from.toString())
            })
        }

        private val TAG = Regex("<[^<>]*>")

        private fun line(text: CharSequence) = FeedText.entities(text.take(4000).replace(TAG, "")).split(' ', '\n', '\t', '\r', '\u00a0', '\u3000').filter { it.isNotEmpty() }.joinToString(" ")

        /** Atom writes a name among other marks, and RSS an address with the name in brackets. */
        fun author(whole: String): String {
            if (whole.isEmpty()) return ""
            // Without patterns, because a field may be megabytes long and made to keep them busy.
            val text = whole.take(4000)
            val start = text.indexOf("<name>")
            val end = if (start < 0) -1 else text.indexOf("</name>", start)
            if (end > 0) return ArticleFacts.name(line(text.substring(start + 6, end))).orEmpty()
            val open = text.indexOf('@').let { if (it < 0) -1 else text.indexOf('(', it) }
            val close = text.lastIndexOf(')')
            return ArticleFacts.name(line(if (open in 0 until close) text.substring(open + 1, close) else text)).orEmpty()
        }

        fun seconds(text: String): Int {
            val parts = text.trim().split(':').map { it.substringBefore('.').toIntOrNull()?.takeIf { number -> number >= 0 } ?: return 0 }
            return if (parts.size > 3) 0 else parts.fold(0L) { sum, part -> sum * 60 + minOf(part, 1_000_000) }.coerceAtMost(1_000_000).toInt()
        }

        private val MAIL = Regex("^(?:[A-Za-z]{2,9},?\\s+)?(\\d{1,2})\\s+([A-Za-z]{3})[a-z]*\\s+(\\d{4})\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?\\s*([A-Za-z]+|[+-]\\d{2}:?\\d{2})?")
        private val PLAIN = Regex("^(\\d{4})-(\\d{2})-(\\d{2})(?:[T ](\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.\\d+)?)?\\s*(Z|[+-]\\d{2}:?\\d{2})?)?")
        private val MONTHS = listOf("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")
        private val ZONES = mapOf("EST" to -5, "EDT" to -4, "CST" to -6, "CDT" to -5, "MST" to -7, "MDT" to -6, "PST" to -8, "PDT" to -7, "BST" to 1, "CET" to 1, "CEST" to 2, "JST" to 9)

        fun date(whole: String): Long? {
            val text = whole.trim().take(100)
            return try {
                MAIL.find(text)?.destructured?.let { (day, month, year, hour, minute, second, zone) -> moment(year, MONTHS.indexOf(month.lowercase()) + 1, day, hour, minute, second, zone) }
                    ?: PLAIN.find(text)?.destructured?.let { (year, month, day, hour, minute, second, zone) -> moment(year, month.toInt(), day, hour, minute, second, zone) }
            } catch (_: DateTimeException) { null }
        }

        /** The few that name no zone mean the one of the world. */
        private fun moment(year: String, month: Int, day: String, hour: String, minute: String, second: String, zone: String): Long {
            val offset: ZoneId = if (zone.startsWith("+") || zone.startsWith("-")) ZoneOffset.of(zone) else ZoneOffset.ofHours(ZONES[zone.uppercase()] ?: 0)
            // A minute may have 61 seconds.
            val time = if (hour.isEmpty()) LocalTime.MIDNIGHT else LocalTime.of(hour.toInt(), minute.toInt(), (second.toIntOrNull() ?: 0).coerceAtMost(59))
            return LocalDate.of(year.toInt(), month, day.toInt()).atTime(time).atZone(offset).toEpochSecond()
        }
    }
}
