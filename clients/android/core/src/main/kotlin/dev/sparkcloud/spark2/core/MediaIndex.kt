package dev.sparkcloud.spark2.core

private val summarySuffix = Regex("""(?:^| |\d)节目总结$""")

internal val ShelfItem.writtenRole: MeetingRole?
    get() = when {
        overview != true -> null
        title == source || title.startsWith("大会总结") -> MeetingRole.OVERVIEW
        else -> MeetingRole.THEME
    }

/** Fallback for shelf records without a local body or programme folder. */
internal fun mediaOverviewTitle(category: String?, title: String, source: String?): Boolean {
    if (category == "会议") return title.startsWith("大会总结") || title.isNotBlank() && title == source
    if (category != "播客") return false
    if (source.isNullOrBlank()) return summarySuffix.containsMatchIn(title)
    return programmeSummaryName(title, source)
}

internal fun programmeSummaryName(title: String, source: String): Boolean {
    // Keep the directory's existing comparison: a folder cannot bear every sign of a name.
    fun letters(text: String) = text.filter(Char::isLetterOrDigit)
    val rest = letters(title).replace(letters(source), "")
    return title == source || rest.isEmpty() || rest == "节目总结" || rest == "总结"
}

/** Legacy service identifiers sometimes preserve the episode or talk folder. */
internal fun isMediaDetailPath(id: String): Boolean =
    id.startsWith("local:") && id.split('/').any { it == "speech" || it == "notes" || it == "transcripts" }

/** The same programme, or a single edition of a conference, across old and new library layouts. */
data class MediaSource(val series: String, val year: String = "") {
    val title get() = if (year.isEmpty()) series else SparkText.spaced(series, year)

    companion object {
        private val yearOnly = Regex("""(?:19|20)[0-9]{2}(?: ?年)?""")
        private val token = Regex("""(?:^|[ _·(（-]|(?<=[一-鿿])(?=[0-9]{4}(?: ?年)?$))((?:19|20)[0-9]{2})(?: ?年)?(?![0-9])""")
        private val wrapped = Regex("""[(（](?:19|20)[0-9]{2}(?: ?年)?[)）]""")
        private val spaces = Regex("""\s+""")

        fun of(source: String, meeting: Boolean, id: String = ""): MediaSource {
            val root = if (meeting) "会议" else "播客"
            fun folder(path: String, file: Boolean): List<String> {
                val parts = path.removePrefix("local:").split('/').filter(String::isNotBlank)
                val start = parts.indexOf(root)
                if (start < 0) return emptyList()
                val tail = parts.drop(start + 1).dropLast(if (file) 1 else 0)
                return if (tail.lastOrNull() in listOf("speech", "transcripts")) tail.dropLast(1) else tail
            }
            val raw = source.trim()
            val parts = folder(id, true).ifEmpty { folder(raw, false) }
            if (!meeting) {
                val name = if (raw.isEmpty() || raw.contains("播客/")) parts.firstOrNull() ?: raw else raw
                return MediaSource(name.ifBlank { "未标注节目" })
            }
            var name = parts.firstOrNull() ?: raw
            val next = parts.getOrNull(1).orEmpty()
            val edition = when {
                yearOnly.matches(name) && next.isNotEmpty() -> name.take(4).also { name = next }
                yearOnly.matches(next) -> next.take(4)
                else -> ""
            }
            val year = token.find(name)?.groupValues?.get(1) ?: edition
            val series = name.replace(wrapped, " ").replace(token, " ").trim(' ', '·', '-', '_', '/').replace(spaces, " ")
            return MediaSource(series.ifEmpty { "未标注会议" }, year)
        }
    }
}

class MediaIndex(groups: List<Gathering>, meeting: Boolean) {
    data class Row(val group: Gathering, val talk: Talk)
    data class Lead(val row: Row, val resumed: Boolean, val percent: Int?)
    // A source consisting only of summaries or briefs is still reachable in the directory.
    val sources = groups.distinctBy { it.name }
    val rows = sources.flatMap { group -> group.talks.map { Row(group, it) } }
        .sortedWith(compareByDescending<Row> { if (meeting) it.talk.updated else it.talk.moment }.thenBy { it.talk.item.id })
        .distinctBy { it.talk.key }
    private val briefs = if (meeting) emptyList() else sources.flatMap { group -> group.shorts.map { Row(group, it) } }

    private val byKey = (rows.asSequence() + briefs.asSequence()).withIndex().associateBy { it.value.talk.key }

    fun recommendations(lead: ShelfItem.Key?, excluding: String?): List<Row> {
        val anchor = lead?.let(byKey::get)?.value
            ?: rows.firstOrNull { it.group.name == excluding }
        val words = mediaTerms(anchor?.talk?.title.orEmpty())
        val candidates = rows.asSequence().withIndex().filter { (_, row) -> row.talk.key != lead && row.group.name != excluding }
        val older = candidates.filter { it.index >= 6 }.take(160).toList()
        val pool = if (excluding == null && older.size >= 3) older.asSequence() else candidates
        return pool.take(160).map { (_, row) ->
            val matched = words.intersect(mediaTerms(row.talk.title)).size
            val sameSource = if (row.group.name == anchor?.group?.name) 2 else 0
            val sameTrack = if (anchor?.talk?.track != null && row.talk.track == anchor.talk.track) 3 else 0
            val unread = if (row.talk.item.read == true) 0 else 1
            row to (sameSource + sameTrack + unread + minOf(4, matched * 2))
        }.sortedByDescending { it.second }.take(24).map { it.first }.toList()
    }

    private fun mediaTerms(title: String): Set<String> = MEDIA_WORD.findAll(title.lowercase()).flatMap { match ->
        val word = match.value
        if (word.any { it in '\u3400'..'\u9fff' }) word.windowed(2).asSequence()
        else sequenceOf(word).filter { it.length >= 3 && it !in MEDIA_COMMON }
    }.toSet()

    private companion object {
        val MEDIA_WORD = Regex("""[\p{L}\p{N}]+""")
        val MEDIA_COMMON = setOf("the", "and", "for", "with", "how", "from")
    }

    internal fun lead(keys: Sequence<ShelfItem.Key> = byKey.keys.asSequence(), record: (ShelfItem.Key) -> ReadingRecord?): Lead? {
        var time = Long.MIN_VALUE
        var bestRank = Int.MAX_VALUE
        var result: Lead? = null
        for (key in keys) {
            val (rank, row) = byKey[key] ?: continue
            val value = record(row.talk.key) ?: continue
            val moved = value.moved ?: continue
            if (moved < time || (moved == time && rank >= bestRank) || (value.read?.value ?: row.talk.item.read) == true) continue
            val section = value.section ?: continue
            if ((value.places[section]?.paragraph ?: 0) <= 0) continue
            val percent = value.part?.takeIf { it > 0f && it < 1f }?.let { (it * 100).toInt().coerceIn(1, 99) }
            bestRank = rank
            time = moved
            result = Lead(row, true, percent)
        }
        return result ?: rows.firstOrNull()?.let { Lead(it, false, null) }
    }
}

fun Connection.mediaLead(index: MediaIndex): MediaIndex.Lead? {
    // Without merged service aliases only articles with local reading history can resume.
    if (guests == null) return index.lead(store.all.keys.asSequence()) { store.record(it) }
    return index.lead { key -> records(key).maxByOrNull { it.moved ?: 0 } }
}

/** The local collection keeps the agenda order independent of the home feed.
 * Compute both orders once, including the expensive update key for each event. */
class MediaArchive(groups: List<Gathering>, meeting: Boolean) {
    companion object {
        val newestFirst = compareByDescending<Talk> { it.moment }.thenBy { it.item.id }
    }

    val total = groups.sumOf { it.talks.size + if (meeting) 0 else it.shorts.size }
    val latestShow = if (meeting) null else groups.asSequence().filter { it.latest != null }.maxByOrNull { it.latest?.moment ?: Long.MIN_VALUE }
    val bySource = groups.filterNot { it === latestShow }
    val byUpdate = if (!meeting) emptyList() else groups.map { it to it.updated }
        .sortedByDescending { it.second }.map { it.first }
    private val entries = if (meeting) emptyList() else groups.flatMap { group ->
        (group.talks + group.shorts).map { MediaIndex.Row(group, it) }
    }.filter { it.talk.key != latestShow?.latest?.key }.distinctBy { it.talk.key }
    val sources = entries.associate { it.talk.key to it.group.media.title }
    val timeline = entries.map { it.talk }.sortedWith(newestFirst)
}
