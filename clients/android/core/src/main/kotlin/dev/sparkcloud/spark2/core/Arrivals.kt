package dev.sparkcloud.spark2.core

/** The categories whose new pieces stand together, one line for each meeting or programme. */
internal val GATHERED = setOf("会议", "播客")

/** What came lately, as 「新到」 of 「今天」 lists it: one article, or what one meeting or one programme brought. */
sealed interface Arrival {
    data class Article(val item: ShelfItem) : Arrival
    data class Batch(val category: String, val name: String, val count: Int, val updated: Long) : Arrival

    val id: String get() = when (this) {
        is Article -> item.key.kind.name + "/" + item.key.id + if (item.away == null) "" else "/away"
        is Batch -> "$category\n$name"
    }
}

/** What stands on the blue of 「今天」: today's brief, or else the last words that the person marked or wrote down, and the article they belong to. */
data class Edition(val kind: Kind, val item: ShelfItem, val words: String) {
    enum class Kind { BRIEF, HIGHLIGHT, NOTE }

    companion object {
        /** At most four lines of a phone, counted as the design does: a Chinese character 1, other letters 0.6. */
        const val MOST = 66.0

        internal fun cut(text: String): String {
            var wide = 0.0
            var end = 0
            while (end < text.length) {
                val point = text.codePointAt(end)
                wide += if (point >= 0x2E80) 1.0 else 0.6
                if (wide > MOST) return text.substring(0, end).trimEnd() + "…"
                end += Character.charCount(point)
            }
            return text
        }
    }
}

/** Of the last seven days, today among them. Null where only a service has the lists. */
suspend fun Connection.arrivals(limit: Int = 40): List<Arrival>? {
    val library = library ?: return null
    val since = java.time.Instant.ofEpochSecond(session.now()).atZone(java.time.ZoneId.systemDefault()).toLocalDate().minusDays(6).atStartOfDay(java.time.ZoneId.systemDefault()).toEpochSecond()
    val found = try { library.arrivals(since, limit, store.freshStates(), guests?.snapshot(), folding()) } catch (_: LocalLibrary.Problem) { return null }
    lately = found
    return found
}

/** Today's brief where one was made or came, else the last highlight, or the last 随手记 when that is newer. */
suspend fun Connection.edition(): Edition? {
    val library = library ?: return null
    return try {
        val states = store.freshStates()
        val snapshot = guests?.snapshot()
        val midnight = day(session.now()).atStartOfDay(java.time.ZoneId.systemDefault()).toEpochSecond()
        library.todaysBrief(midnight, PhoneBrief.day(session.now()), states, snapshot)?.let { (item, words) -> return Edition(Edition.Kind.BRIEF, item, words) }
        val marks = (store.all.entries.map { it.key to it.value } + guests?.service?.store?.all?.entries?.map { it.key.copy(isAway = true) to it.value }.orEmpty())
            .flatMap { (key, record) -> record.highlights.mapNotNull { mark -> mark.quote?.takeIf { it.isNotBlank() }?.let { Triple(key, mark.created, it) } } }
            .sortedByDescending { it.second }.take(20)
        // The article may be in the trash.
        val mark = marks.firstNotNullOfOrNull { (key, moment, words) -> library.listed(key, states, snapshot)?.let { Triple(it, moment, words) } }
        val note = library.lastNote()
        val found = when {
            mark != null && mark.second >= (note?.first?.updated ?: 0) -> Edition(Edition.Kind.HIGHLIGHT, mark.first, Edition.cut(ArticleText.plain(mark.third)))
            note != null -> Edition(Edition.Kind.NOTE, note.first, Edition.cut(note.second))
            else -> null
        }
        found
    } catch (_: LocalLibrary.Problem) { null }
}
