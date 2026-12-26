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

/** What was marked and written about one article, as the cards of 「读书笔记」 and the page of one article show it. */
data class ArticleNotes(val article: ShelfItem.Key, val title: String, /** In the order of the text. The words are empty where a phone does not keep them. */ val quotes: List<LookBack.Quote>, val reflection: String) {
    val remarks get() = quotes.count { it.note.isNotBlank() }
    /** Unix seconds of the newest highlight. */
    val latest get() = quotes.maxOfOrNull { it.created }
    /** What the line below the title says: what was written after reading, else the first note, else the first words that were marked. */
    val line get() = reflection.ifEmpty { quotes.firstOrNull { it.note.isNotBlank() }?.note ?: quotes.firstOrNull { it.words.isNotEmpty() }?.words.orEmpty() }
}

/** By article, what the person marked and wrote. Null when the library cannot be read now. */
suspend fun Connection.articleNotes(): Map<ShelfItem.Key, ArticleNotes>? {
    val library = library ?: return null
    val own = try { library.all().filter { !it.archived } } catch (_: LocalLibrary.Problem) { return null }
    val away = guests?.meld?.guests?.values?.map { it.row }.orEmpty()
    return (own.map { ShelfItem.Key(ResourceKind.DOC, it.id) to it.title } + away.map { it.key to it.title }).mapNotNull { (key, title) ->
        val records = records(key)
        if (records.none { it.hasNotes }) return@mapNotNull null
        key to ArticleNotes(key, title, passages(key, title, records.flatMap { it.highlights }), records.map { it.reflection.trim() }.filter { it.isNotEmpty() }.distinct().joinToString("\n\n"))
    }.toMap()
}

/**
 * The highlights in the order of the text. What two names of an article say about one of them is all kept, and what was marked in one go
 * over several paragraphs reads as one, with the note that stands at its end. As `ArticleNotes.passages` in LookBack.swift.
 */
internal fun passages(article: ShelfItem.Key, title: String, all: List<Highlight>): List<LookBack.Quote> {
    val found = all.groupBy { it.key }.values.map { same ->
        same.first() to LookBack.Quote(article, title, same.first().id, same.firstNotNullOfOrNull { it.quote?.takeIf(String::isNotBlank) }.orEmpty(),
                                       same.map { it.note }.filter { it.isNotBlank() }.distinct().joinToString("\n\n"), same.first().created)
    }.sortedWith(compareBy<Pair<Highlight, LookBack.Quote>>({ if (it.first.section == ReadingSection.SUMMARY) 0 else 1 }, { it.first.paragraph }, { it.first.leaf }, { it.first.start }))
    val joined = mutableListOf<Pair<Highlight, LookBack.Quote>>()
    for (one in found) {
        val last = joined.lastOrNull()
        // The parts of one go were made at the same moment.
        if (last != null && last.second.note.isEmpty() && last.first.section == one.first.section && last.second.created == one.second.created) {
            joined[joined.lastIndex] = last.first to last.second.copy(words = listOf(last.second.words, one.second.words).filter { it.isNotEmpty() }.joinToString("\n"),
                                                                      // A note written now goes to the last part, so that the parts stay together.
                                                                      id = one.second.id, note = one.second.note)
        } else joined += one
    }
    return joined.map { it.second }
}

/** The page of an article whose notes are shown without opening it. */
fun Connection.noted(article: ShelfItem.Key): ReaderPage? = page(article)?.also { it.refresh() }
