package dev.sparkcloud.spark2.core

/** The same programme, or a single edition of a conference, across old and new library layouts. */
data class MediaSource(val series: String, val year: String = "") {
    val title get() = if (year.isEmpty()) series else "$series $year"

    companion object {
        private val yearOnly = Regex("""(?:19|20)[0-9]{2}年?""")
        private val token = Regex("""(?:^|[ _·(（-])((?:19|20)[0-9]{2})年?(?![0-9])""")
        private val wrapped = Regex("""[(（](?:19|20)[0-9]{2}年?[)）]""")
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

class MediaIndex(groups: List<Gathering>) {
    data class Row(val group: Gathering, val talk: Talk)
    data class Lead(val row: Row, val resumed: Boolean, val percent: Int?)
    val rows = groups.flatMap { group -> group.all.map { Row(group, it) } }
        .sortedByDescending { it.talk.updated }.distinctBy { it.talk.key }
    val sources = rows.distinctBy { it.group.name }.map { it.group }

    internal fun lead(record: (ShelfItem.Key) -> ReadingRecord?): Lead? {
        var time = Long.MIN_VALUE
        var result: Lead? = null
        for (row in rows) {
            val value = record(row.talk.key) ?: continue
            val moved = value.moved ?: continue
            if (moved <= time || (value.read?.value ?: row.talk.item.read) == true) continue
            val section = value.section ?: continue
            if ((value.places[section]?.paragraph ?: 0) <= 0) continue
            val percent = value.part?.takeIf { it > 0f && it < 1f }?.let { (it * 100).toInt().coerceIn(1, 99) }
            time = moved
            result = Lead(row, true, percent)
        }
        return result ?: rows.firstOrNull()?.let { Lead(it, false, null) }
    }
}

fun Connection.mediaLead(index: MediaIndex) = index.lead { key -> records(key).maxByOrNull { it.moved ?: 0 } }
