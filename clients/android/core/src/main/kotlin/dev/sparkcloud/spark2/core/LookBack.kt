package dev.sparkcloud.spark2.core

import kotlin.random.Random
import kotlinx.coroutines.withContext

/** What the page 「复盘」 begins with. It is counted from what the person did, and no model is asked. */
class LookBack internal constructor(
    /** Articles that were read, and highlights that were made, during the last seven days. */
    val read: Int, val marked: Int,
    /** The topic of most highlights of these days. Null without enough of them. */
    val top: Top?,
    /** Earlier highlights, in another order every day. */
    val quotes: List<Quote>,
    /** Articles with notes, and all highlights. */
    val noted: Int, val marks: Int,
    /** Articles with words of the person: a remark or a reflection. */
    val remarked: Int,
    val reports: Int, val topics: Int,
) {
    class Top(val name: String, val quotes: List<Quote>)

    /** Words of an article that the person marked. */
    data class Quote(val article: ShelfItem.Key, val title: String, val id: String, val words: String, val note: String, /** Unix seconds. */ val created: Long)

    internal companion object {
        const val DAYS = 7
        private const val WEEK = DAYS * 86_400L
        /** Fewer say nothing about what somebody cares for. */
        const val LEAST = 4

        /** One article with everything that is known about it. */
        class Read(val key: ShelfItem.Key, val title: String, val opened: Long?, val marks: List<Highlight>, val tags: List<String>, val isNoted: Boolean, val isReflected: Boolean = false)

        fun of(all: List<Read>, wrong: Map<String, Long>, reports: Int, topics: Int, now: Long): LookBack {
            val since = now - WEEK
            fun quote(one: Read, mark: Highlight) = mark.quote?.takeIf { it.isNotBlank() }?.let { Quote(one.key, one.title, mark.id, it, mark.note, mark.created) }
            val late = all.map { one -> one to one.marks.filter { it.created in since..now } }.filter { it.second.isNotEmpty() }
            val marked = late.sumOf { it.second.size }
            val best = if (marked < LEAST) null else late.flatMap { (one, marks) -> one.tags.map { it to marks.size } }.groupBy({ it.first }, { it.second }).mapValues { it.value.sum() }
                .entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).firstOrNull()?.key
            val top = best?.takeIf { name -> wrong[name]?.let { now - it in 0 until WEEK } != true }
                ?.let { name -> Top(name, late.filter { name in it.first.tags }.flatMap { (one, marks) -> marks.mapNotNull { quote(one, it) } }.sortedByDescending { it.created }) }?.takeIf { it.quotes.isNotEmpty() }
            // What was marked a moment ago needs no reminder.
            val (new, old) = all.flatMap { one -> one.marks.mapNotNull { quote(one, it) } }.sortedBy { it.id }.shuffled(Random(day(now).toEpochDay())).partition { it.created >= since }
            return LookBack(all.count { it.opened != null && it.opened in since..now }, marked, top, old + new, all.count { it.isNoted }, all.sumOf { it.marks.size },
                            all.count { one -> one.isReflected || one.marks.any { it.note.isNotBlank() } }, reports, topics)
        }
    }
}

/** What the person wrote about one article, as its row in 「读书笔记」 says it. */
data class Jottings(val marks: Int, val notes: Int, val reflections: Int) {
    override fun toString() = listOfNotNull("${marks}处划线".takeIf { marks > 0 }, "${notes}条批注".takeIf { notes > 0 }, "${reflections}篇读后感".takeIf { reflections > 0 }).joinToString("，")
}

fun Connection.jottings(item: ShelfItem): Jottings = records(item.key).let { all ->
    val marks = all.flatMap { it.highlights }.distinctBy { it.key }
    Jottings(marks.size, marks.count { it.note.isNotBlank() }, all.map { it.reflection.trim() }.filter { it.isNotEmpty() }.distinct().size)
}

/** Null when the library cannot be read now. */
suspend fun Connection.lookBack(): LookBack? {
    val library = library ?: return null
    val now = session.now()
    val entries = try { library.all().filter { !it.archived } } catch (_: LocalLibrary.Problem) { return null }
    val wrong = library.topicChoices().wrong
    val away = guests?.meld?.guests?.values?.map { it.row }.orEmpty()
    val all = (entries.map { ShelfItem.Key(ResourceKind.DOC, it.id) to it.title } + away.map { it.key to it.title }).mapNotNull { (key, title) ->
        val records = records(key)
        if (records.all { it == ReadingRecord() }) return@mapNotNull null
        LookBack.Companion.Read(key, title, records.mapNotNull { listOfNotNull(it.stayed, it.moved).maxOrNull() }.maxOrNull(), records.flatMap { it.highlights }.distinctBy { it.key },
                                records.flatMap { it.tags }.distinct(), records.any { it.hasNotes }, records.any { it.reflection.isNotBlank() })
    }
    val topics = topicCount()
    val reports = entries.count { it.category == "报告" } + away.count { it.category == "报告" }
    return withContext(session.background) { LookBack.of(all, wrong, reports, topics, now) }.also { looked = it }
}

/** How many topics the page 「主题」 has. */
suspend fun Connection.topicCount(): Int =
    try { library?.texts().orEmpty().flatMapTo(HashSet()) { store.record(ShelfItem.Key(ResourceKind.DOC, it.id)).tags }.size } catch (_: LocalLibrary.Problem) { 0 }

/** The topic is not what the person cares about, so it does not come back during the next days. */
suspend fun Connection.dismiss(top: LookBack.Top) {
    val now = session.now()
    library?.decide { it.copy(wrong = it.wrong.filterValues { day -> now - day < LookBack.DAYS * 86_400L } + (top.name to now)) }
    store.touch()
}

/** The page of an article whose notes are shown without opening it. */
fun Connection.noted(article: ShelfItem.Key): ReaderPage? = page(article)?.also { it.refresh() }
