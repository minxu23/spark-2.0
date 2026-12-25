package dev.sparkcloud.spark2.core

import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

/** The tags of one article, what the service has of them, and where they come from. The rules are those of `Tags.swift`. */
@Serializable
@ConsistentCopyVisibility
data class ArticleTags internal constructor(
    /** In the order in which they came. */
    val names: List<String> = emptyList(),
    /** What this phone and the service had in common, and what was sent since and perhaps arrived. */
    internal val agreed: List<String> = emptyList(),
    internal val sent: List<String>? = null,
    /** Those that a model gave. Another summary gives others instead of them. */
    internal val given: List<String> = emptyList(),
    /** Those that the person took away. No model brings them back. */
    internal val dropped: List<String> = emptyList(),
    /** The accounts that tags came from, in the library of this phone. Also of tags that were taken away, because they may come back. */
    private val origins: Map<String, String> = emptyMap(),
) {
    /** The accounts of the tags that the article has now. */
    internal val sources get() = origins.filterKeys { it in names }

    internal val waits get() = names.toSet() != agreed.toSet()
    /** What the service has yet to hear. Empty takes all of them away. */
    internal val missing get() = names.takeIf { waits }

    /** A choice of the person, here or on another device. */
    internal fun with(wanted: List<String>, origin: String? = null): ArticleTags {
        val new = cleaned(wanted)
        if (new == names) return this
        val old = names.toSet()
        return copy(names = new, dropped = (dropped.filter { it !in new } + names.filter { it !in new }).takeLast(REMEMBERED), given = given.filter { it in new },
                    origins = if (origin == null) origins else origins + new.filter { it !in old }.associateWith { origin }).tidy()
    }

    /** What a model found. The tags of the person stay as they are. */
    internal fun giving(found: List<String>): ArticleTags {
        val own = names.filter { it !in given }
        val new = cleaned(found).filter { it !in own && it !in dropped }
        val all = cleaned(own + new)
        return copy(names = all, given = new.filter { it in all }).tidy()
    }

    private fun tidy() = copy(origins = origins.filterKeys { it in names || it in dropped })

    // The service

    internal fun trying(tags: List<String>) = copy(sent = tags)
    internal fun arrived(tags: List<String>) = copy(agreed = tags, sent = null)
    /** The service was set back to an older copy. */
    internal fun startedOver() = copy(agreed = emptyList(), sent = null)

    internal fun joined(theirs: List<String>): ArticleTags {
        val service = cleaned(theirs)
        // What was sent may have arrived, and what it left out may be gone there.
        val base = (names + service).filter { if (it in service) it in agreed || sent != null && it in sent else it in agreed && (sent == null || it in sent) }.toSet()
        return with(joined(names, service, base)).arrived(service)
    }

    companion object {
        /** As much as the service takes. One tag that it refuses would keep every other choice about the article from it. */
        const val LONGEST = 64
        const val MOST = 50
        /** About a topic with so many articles a report can be written, as in Spark 1.0. */
        const val LEAST = 3
        private const val REMEMBERED = 200
        private val VISIBLE = Regex("[^\\s\\p{Z}\\p{C}]")
        private val SPACE = Regex("[\\s\\p{Z}]+")

        /** A tag as the service takes it. Null when nothing is left of it. */
        fun cleaned(name: String): String? =
            SparkText.nfc(name).replace(SPACE, " ").trim().firstPoints(LONGEST).trim().takeIf { SparkText.hasVisibleText(it) && VISIBLE.containsMatchIn(it) }

        internal fun cleaned(names: List<String>) = names.mapNotNull { cleaned(it) }.distinct().take(MOST)

        /** Every side counts with what it added and what it took away since both had [base]. */
        internal fun joined(mine: List<String>, theirs: List<String>, base: Set<String>): List<String> {
            val own = mine.toSet()
            val other = theirs.toSet()
            return cleaned(theirs.filter { it in own || it !in base } + mine.filter { it !in other && it !in base })
        }

        private val COMMAS = Regex("[，,、;；]")

        /** The tags in an answer of a model, as Spark 1.0 reads them. */
        internal fun read(line: String) = found(line.split(COMMAS), 4)

        /** A whole sentence is no tag. */
        internal fun found(names: List<String>, most: Int) =
            cleaned(names.map { name -> name.trim { it in " #\"`*[]<>。" } }).filter { it.codePointCount(0, it.length) <= 12 && it != "无" }.take(most)
    }
}

/** The articles of the library by their tags. */
class Topics internal constructor(texts: List<LibraryText>, states: Map<String, LocalLibrary.State>, private val kinds: Map<String, Kind> = emptyMap(), private val apart: Set<String> = emptySet(), since: String = "9") {
    @Serializable
    enum class Kind(val title: String) { TECHNOLOGY("技术"), ORGANIZATION("机构"), BUSINESS("商业") }

    data class Topic(val name: String, val count: Int, /** So many of them came lately. */ val fresh: Int = 0)

    /** Two tags that perhaps mean the same. The one with more articles comes first. */
    data class Pair(val one: Topic, val other: Topic)

    private val articles = mutableMapOf<String, MutableList<LibraryText>>().also { all -> for (text in newest(texts)) for (tag in states[text.id]?.tags.orEmpty()) all.getOrPut(tag) { mutableListOf() } += text }

    /** Those of most articles first. */
    val all: List<Topic> = articles.map { (name, texts) -> Topic(name, texts.size, texts.count { it.collected >= since }) }.sortedWith(ORDER)

    /** What grew most during the last thirty days. */
    val latest get() = all.filter { it.fresh > 0 }.sortedWith(compareByDescending<Topic> { it.fresh }.then(ORDER)).take(5)

    /** As in Spark 1.0, a topic is about technology until somebody says otherwise. */
    fun kind(name: String) = kinds[name] ?: Kind.TECHNOLOGY
    fun of(kind: Kind) = all.filter { kind(it.name) == kind }
    fun named(name: String) = all.firstOrNull { it.name == name }
    fun articles(name: String): List<ShelfItem.Key> = articles[name].orEmpty().map { ShelfItem.Key(ResourceKind.DOC, it.id) }

    /** So few fit on one page and need no order. */
    val isSmall get() = all.size < 40

    val alike: List<Pair> by lazy { alike(all, apart) }

    fun search(words: String): List<Topic> = SearchWords(words).let { sought -> if (sought.isEmpty) emptyList() else all.filter { sought.stand(it.name) } }

    internal companion object {
        private val ORDER = compareByDescending<Topic> { it.count }.thenBy { it.name }
        private val ENDS = listOf("技术", "行业", "产业", "领域", "公司", "系统")
        const val FRESH_DAYS = 30

        /** [all] begins with those of most articles. */
        fun alike(all: List<Topic>, apart: Set<String>): List<Pair> {
            val found = mutableListOf<Pair>()
            fun add(one: Topic, other: Topic) { if (pair(one.name, other.name) !in apart && found.none { it.one == one && it.other == other }) found += Pair(one, other) }
            for (same in all.groupBy { folded(it.name) }.values) for (other in same.drop(1)) add(same[0], other)
            // 「储能」 and 「储能技术」.
            val known = all.reversed().associateBy { folded(it.name) }
            for (topic in all) for (end in ENDS) folded(topic.name).let { if (it.length > end.length + 1 && it.endsWith(end)) known[it.removeSuffix(end)] else null }?.let { other ->
                if (ORDER.compare(topic, other) < 0) add(topic, other) else add(other, topic)
            }
            return found.sortedByDescending { it.one.count + it.other.count }
        }

        fun pair(one: String, other: String) = listOf(one, other).sorted().joinToString("\n")
        /** Neither case nor width nor marks between the letters make another topic. */
        private fun folded(name: String) = java.text.Normalizer.normalize(name, java.text.Normalizer.Form.NFKC).lowercase(java.util.Locale.ROOT).filter(Char::isLetterOrDigit).ifEmpty { name }

        fun ranked(tags: List<List<String>>): List<Topic> = tags.flatMap { it.distinct() }.groupingBy { it }.eachCount().map { Topic(it.key, it.value) }.sortedWith(ORDER)
        fun newest(texts: List<LibraryText>) = texts.sortedWith(compareByDescending<LibraryText> { it.day }.thenBy { it.id })
        fun on(topic: String, texts: List<LibraryText>, states: Map<String, LocalLibrary.State>) = newest(texts.filter { topic in states[it.id]?.tags.orEmpty() })
    }
}

/** What the person decided about topics. It stays on this phone. */
@Serializable
internal data class TopicChoices(val kinds: Map<String, Topics.Kind> = emptyMap(), /** Pairs that are not the same. */ val apart: Set<String> = emptySet(),
                                 /** The topic that did not fit as the one of the week, and the week. */ val wrong: Map<String, Long> = emptyMap())

val ReadingRecord.tags: List<String> get() = tagged?.names.orEmpty()

internal fun ReadingRecord.tagging(change: ArticleTags.() -> ArticleTags): ReadingRecord = copy(tagged = (tagged ?: ArticleTags()).change().takeIf { it != ArticleTags() })

/** Tags belong to articles, and a page without its connection cannot keep any. */
val ReaderPage.canTag get() = canNote && item.kind == ResourceKind.DOC

fun ReaderPage.setTags(tags: List<String>) {
    host.retag(listOf(item.key)) { tags }
    refresh()
}

/** Every change of tags goes this way. Returns the tags that the changed articles had, for whoever wants to take it back. */
fun Connection.retag(articles: Collection<ShelfItem.Key>, change: (List<String>) -> List<String>): Map<ShelfItem.Key, List<String>> {
    if (ended) return emptyMap()
    val earlier = mutableMapOf<ShelfItem.Key, List<String>>()
    for (key in articles) if (key.kind == ResourceKind.DOC) {
        val old = store.record(key).tags
        store.change(key) { record -> record.tagging { with(change(old)) } }
        if (store.record(key).tags != old) earlier[key] = old
        pages[key]?.refresh()
    }
    return earlier
}

/** Another tag in the place of one, everywhere. */
fun Connection.mergeTopics(gone: String, into: String): Map<ShelfItem.Key, List<String>> =
    retag(store.all.filter { gone in it.value.tags }.keys.toList()) { tags -> tags.map { if (it == gone) into else it } }

fun Connection.restoreTags(earlier: Map<ShelfItem.Key, List<String>>) { for ((key, tags) in earlier) retag(listOf(key)) { tags } }

/** The tags of all articles that this phone knows, those of most articles first. */
val Connection.usedTags: List<String> get() = Topics.ranked(store.all.values.map { it.tags }).map { it.name }

/** Null when the library cannot be read now. */
suspend fun Connection.topics(): Topics? {
    val library = library ?: return null
    val texts = try { library.texts() } catch (_: LocalLibrary.Problem) { return null }
    val states = store.states()
    val choices = library.topicChoices()
    val since = day(session.now() - Topics.FRESH_DAYS * 86_400L).toString()
    return withContext(session.background) { Topics(texts, states, choices.kinds, choices.apart, since).also { it.alike } }
}

suspend fun Connection.setKind(topic: String, kind: Topics.Kind) { library?.decide { it.copy(kinds = it.kinds + (topic to kind)) }; store.touch() }
suspend fun Connection.setApart(pair: Topics.Pair, apart: Boolean = true) {
    val name = Topics.pair(pair.one.name, pair.other.name)
    library?.decide { it.copy(apart = if (apart) it.apart + name else it.apart - name) }
    store.touch()
}
