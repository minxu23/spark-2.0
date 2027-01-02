package dev.sparkcloud.spark2.core

import java.time.LocalDate
import java.time.Instant
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** A report about several articles that the person asked for. The rules are those of `Review.swift`. */
@Serializable
data class Review(
    val kind: Kind,
    /** How far back the reading or the clippings go. */
    val days: Int = 7,
    val topic: String = "",
    /** What was said longer ago than this is checked against what came later. */
    val months: Int = 6,
    /** The articles that the person chose. */
    val articles: List<String> = emptyList(),
) {
    @Serializable
    enum class Kind {
        @SerialName("reading") READING,
        @SerialName("clips") CLIPS,
        @SerialName("topic") TOPIC,
        @SerialName("claims") CLAIMS,
        @SerialName("picked") PICKED,
        /** All articles with one tag. */
        @SerialName("tag") TAG,
    }

    /** The name of its job until it has a title of its own. */
    val title get() = when (kind) {
        Kind.READING -> "阅读复盘：近${days}天"
        Kind.CLIPS -> "剪藏复盘：近${days}天"
        Kind.TOPIC -> "主题来龙去脉：$topic"
        Kind.CLAIMS -> if (topic.isEmpty()) "观点检验：${months}个月前的判断" else "观点检验：$topic"
        Kind.PICKED -> "综合小结：${articles.size}篇"
        Kind.TAG -> "主题综述：$topic"
    }

    /** What would be sent. The person sees it before anything is. */
    data class Outlook(
        val articles: Int = 0,
        /** So many would fit, of which the latest are used. */
        val all: Int = articles,
        /** How often the model is asked at most. */
        val questions: Int = 1,
        /** Why nothing can be written. */
        val problem: String? = null,
    )

    companion object {
        /** A report has its name from the beginning, so it is written once however often the work is interrupted. */
        internal fun newId() = "report-" + UUID.randomUUID()

        const val WHAT_IS_READ = "打开一篇停留${ReadingRecord.STAY}秒，或者往下读过，就算读过。"
        /** So many articles are looked at for a topic, and so many of them are used. */
        const val MOST_SCREENED = TopicSearch.MOST_SCREENED
        const val MOST_ON_TOPIC = ReviewPrompt.MOST_ON_TOPIC
        const val MOST_OLD = ReviewPrompt.MOST_OLD
        const val MOST_NEW = ReviewPrompt.MOST_NEW
        const val MOST_PICKED = ReviewPrompt.MOST_PICKED

        internal fun stamp(now: Long, model: String): String {
            // LocalTime.ofInstant is missing before Android 12.
            val time = Instant.ofEpochSecond(now).atZone(ZoneId.systemDefault())
            return "${ReviewLead.date(day(now))}${"%02d:%02d".format(java.util.Locale.ROOT, time.hour, time.minute)}（在手机上生成，$model）"
        }
    }
}

/** Gathers what a report is made of. [begun] is when its writing began: every span of time ends there, also when the work goes on another day. */
internal class ReviewDesk(private val review: Review, private val begun: Long, private val texts: List<LibraryText>, private val states: Map<String, LocalLibrary.State>) {
    /** There is nothing to write about. Another try begins anew, because by then there may be. */
    class Nothing(message: String) : Exception(message)

    /** What the last question asks, and what stands around its answer. Kept in a file, so that an interruption changes nothing about it. */
    @Serializable
    class Draft(
        val prompt: String,
        /** Before the title of the model. */
        val prefix: String,
        /** The whole title when the model gives none. */
        val title: String,
        /** Only with a title of the model, which says nothing about the span of time or the topic. */
        val titled: String?,
        /** Lines above the text. */
        val facts: List<String>,
        val lead: String,
        val sources: List<String>,
        val names: List<String>,
        /** More articles whose words may be in the report, although it was not made of them. */
        val seen: List<String>,
    )

    @Serializable
    private class Sides(val old: List<ReviewPrompt.Item>, val new: List<ReviewPrompt.Item>, val remark: String, val seen: List<String>)

    private val topic = review.topic
    private val today = day(begun)
    private val since = begun - review.days * DAY
    private val first = day(since)
    private val period = ReviewLead.period(first, today, review.days)
    private val promptPeriod = ReviewLead.period(first, today, review.days, gap = " ")
    private val written = ReviewLead.date(today)
    /** The day that divides the claims from what came later. */
    private val cutoff: LocalDate = day(begun - review.months * 30 * DAY)

    // Choosing

    private val latest = compareBy<LibraryText>({ it.collected }, { it.id })
    private fun read() = texts.mapNotNull { text -> states[text.id]?.opened?.takeIf { it in since..begun }?.let { text to it } }.sortedBy { it.second }.map { it.first }
    private fun clipped() = texts.filter { it.category == "剪藏" && it.collected >= first.toString() }.sortedWith(latest)
    private fun picked() = review.articles.toSet().let { wanted -> texts.filter { it.id in wanted }.sortedWith(latest) }

    /** Only of a summary can claims be taken, and only it tells in short what came later. */
    private fun sides(texts: List<LibraryText>): Pair<List<LibraryText>, List<LibraryText>> {
        val (old, new) = texts.filter { it.isSummarized }.sortedWith(compareByDescending<LibraryText> { it.day }.thenByDescending { it.id }).partition { it.day < cutoff.toString() }
        return old.take(ReviewPrompt.MOST_OLD) to new.take(ReviewPrompt.MOST_NEW)
    }

    private val onTopic = if (topic.isEmpty()) "" else "跟「$topic」相关、"
    private val nothingOld = "${review.months}个月以前${onTopic}写过小结的内容一篇都没有，没有可检验的判断。"
    private val nothingNew = "最近${review.months}个月${onTopic}写过小结的内容一篇都没有，没有可以对照的。"

    fun outlook(): Review.Outlook = when (review.kind) {
        Review.Kind.READING -> read().size.let { count -> Review.Outlook(minOf(count, ReviewPrompt.MOST_READ), count, problem = if (count == 0) "近${review.days}天没有阅读记录。${Review.WHAT_IS_READ}" else null) }
        Review.Kind.CLIPS -> clipped().size.let { count -> Review.Outlook(minOf(count, ReviewPrompt.MOST_CLIPS), count, problem = if (count == 0) "近${review.days}天没有剪藏。" else null) }
        Review.Kind.PICKED -> picked().size.let { count ->
            Review.Outlook(count, problem = if (count < 2) TOO_FEW else if (count > ReviewPrompt.MOST_PICKED) "一次最多选${ReviewPrompt.MOST_PICKED}篇。" else null)
        }
        Review.Kind.TAG -> Topics.on(topic, texts, states).size.let { count -> Review.Outlook(minOf(count, ReviewPrompt.MOST_WITH_TAG), count, problem = if (count < ArticleTags.LEAST) TOO_FEW_TAGGED else null) }
        Review.Kind.TOPIC -> Review.Outlook(texts.size, questions = 6, problem = if (topic.isEmpty()) "先写下一个主题。" else if (texts.isEmpty()) "资料库里还没有文章。" else null)
        // About a topic there cannot be more than about everything.
        Review.Kind.CLAIMS -> sides(texts).let { (old, new) ->
            Review.Outlook(if (topic.isEmpty()) old.size + new.size else texts.count { it.isSummarized }, questions = if (topic.isEmpty()) 2 else 7,
                           problem = if (old.isEmpty()) "${review.months}个月以前写过小结的内容一篇都没有，没有可检验的判断。" else if (new.isEmpty()) "最近${review.months}个月写过小结的内容一篇都没有，没有可以对照的。" else null)
        }
    }

    // Writing

    private suspend fun items(texts: List<LibraryText>, withText: Boolean = false) = texts.mapNotNull { currentCoroutineContext().ensureActive(); it.item(states[it.id], withText) }
    private fun span(items: List<ReviewPrompt.Item>) = listOf(items.minOf { it.day }, items.maxOf { it.day }).joinToString("至") { ReviewLead.date(LocalDate.parse(it)) }
    private fun used(count: Int, all: Int) = if (count < all) "，用了其中${count}篇" else ""

    private fun draft(prompt: String, items: List<ReviewPrompt.Item>, prefix: String, title: String, titled: String?, facts: List<String>, lead: String, seen: List<String> = emptyList()) =
        Draft(prompt, prefix, title, titled, facts.filter { it.isNotEmpty() }, lead, items.map { it.id }, items.map { it.name }, seen)

    /** Gathers what the last question needs. [keep] stores what earlier steps chose. */
    suspend fun draft(ask: Ask, keep: Keeper, tell: suspend (String) -> Unit): Draft {
        // What an earlier step chose counts, also when the library has less by now.
        if (!keep.has(SIDES)) outlook().problem?.let { throw Nothing(it) }
        return when (review.kind) {
            Review.Kind.READING -> {
                val all = read()
                val items = items(all.takeLast(ReviewPrompt.MOST_READ))
                val known = all.map { it.id }.toSet()
                val unread = texts.count { it.collected >= first.toString() && it.id !in known }
                draft(ReviewPrompt.reading(items, all.size, promptPeriod), items, "阅读复盘：", "阅读复盘：$period", "时间范围：$period",
                      listOf("读了${all.size}篇${used(items.size, all.size)}；这段时间新进来但没读的${unread}篇"), ReviewLead.reading(period, all.size, unread))
            }
            Review.Kind.CLIPS -> {
                val all = clipped()
                val items = items(all.takeLast(ReviewPrompt.MOST_CLIPS))
                val known = all.map { it.id }.toSet()
                val old = texts.filter { it.category == "剪藏" && it.id !in known }
                // What else came in at that time and names one of the tags.
                val tags = all.flatMap { states[it.id]?.tags.orEmpty() }.toSet().filter { it.length >= 2 }
                val near = Topics.newest(texts.filter { text -> text.id !in known && text.collected >= first.toString() && tags.any { text.title.contains(it, true) || text.tldr.contains(it, true) } })
                val related = items(near.take(ReviewPrompt.MOST_RELATED))
                draft(ReviewPrompt.clips(items, promptPeriod, Topics.ranked(old.map { states[it.id]?.tags.orEmpty() }), related), items, "剪藏复盘：", "剪藏复盘：$period", "时间范围：$period",
                      listOf("这段时间存了${all.size}篇${used(items.size, all.size)}，更早的${old.size}篇；资料库里相关的新内容${related.size}篇"), ReviewLead.clips(period, all.size), (related.map { it.id } + old.map { it.id }))
            }
            Review.Kind.PICKED -> {
                val items = items(picked(), withText = true)
                if (items.size < 2) throw Nothing(TOO_FEW)
                draft(ReviewPrompt.picked(items), items, "综合小结：", ReviewPrompt.pickedTitle(items[0].title, items.size), null, listOf("选了${items.size}篇"), ReviewLead.picked(items.size, written))
            }
            Review.Kind.TAG -> {
                val all = Topics.on(topic, texts, states)
                val items = items(all.take(ReviewPrompt.MOST_WITH_TAG))
                if (items.size < ArticleTags.LEAST) throw Nothing(TOO_FEW_TAGGED)
                draft(ReviewPrompt.tag(topic, items, all.associate { it.id to it.kind }, all.size), items, "主题综述：", review.title, null,
                      listOf("主题：$topic", "读了${items.size}篇" + if (all.size > items.size) "（${ReviewPrompt.limit(all.size).replace(" ", "")}）" else ""), ReviewLead.tag(topic, items.size, span(items), written))
            }
            Review.Kind.TOPIC -> {
                val (found, sought) = search(texts, ask, keep, tell)
                val items = items(found.take(ReviewPrompt.MOST_ON_TOPIC))
                if (items.size < 3) throw Nothing(if (items.isEmpty()) "资料库里没有找到跟「$topic」相关的内容。" else "资料库里跟「$topic」相关的内容只有${items.size}篇，不够复盘。")
                tell("正在用${items.size}篇写来龙去脉")
                val span = span(items)
                draft(ReviewPrompt.topic(topic, items), items, "来龙去脉：", review.title, "检索的主题：$topic", listOf("材料${items.size}篇，时间跨度$span", sought.remark),
                      ReviewLead.topic(topic, items.size, span, written), sought.sampled)
            }
            Review.Kind.CLAIMS -> {
                val sides = keep.get<Sides>(SIDES) {
                    val result = if (topic.isEmpty()) null else search(texts.filter { it.isSummarized }, ask, keep, tell)
                    val (old, new) = sides(result?.first ?: texts)
                    Sides(items(old), items(new), result?.second?.remark.orEmpty(), result?.second?.sampled.orEmpty())
                }
                if (sides.old.isEmpty()) throw Nothing(nothingOld)
                if (sides.new.isEmpty()) throw Nothing(nothingNew)
                val items = sides.old + sides.new
                // Before the first of two long questions, because an article may be gone after it.
                keep.accounts(items.map { it.id } + sides.seen, states)
                tell("正在从${sides.old.size}篇较早的内容里摘判断")
                val claims = ReviewPrompt.claims(ask.ask(ReviewPrompt.extraction(sides.old, topic), 6000, 600), sides.old)
                if (claims.isEmpty()) throw Nothing("较早的内容里没有摘出能检验的判断或预测。")
                tell("正在对照之后的${sides.new.size}篇检验${claims.size}条判断")
                val day = ReviewLead.date(cutoff)
                draft(ReviewPrompt.verdict(claims, sides.new, topic), items, "", review.title, null,
                      listOf("判断取自${day}以前的${sides.old.size}篇，对照之后的${sides.new.size}篇，共${claims.size}条", sides.remark),
                      ReviewLead.claims(topic, day, sides.old.size, sides.new.size, claims.size, written), sides.seen)
            }
        }
    }

    /** The articles about the topic, the best ones first. */
    private suspend fun search(texts: List<LibraryText>, ask: Ask, keep: Keeper, tell: suspend (String) -> Unit): Pair<List<LibraryText>, TopicSearch.Sought> {
        tell("正在看主题在资料库里怎么用")
        val sought = keep.get<TopicSearch.Sought>("sought") { TopicSearch.seek(topic, texts, begun, ask) }
        tell("正在检索${texts.size}篇")
        val all = keep.get<List<TopicSearch.Candidate>>("candidates") { TopicSearch.candidates(sought, texts) }
        tell("正在判断${all.size}篇的相关度")
        val known = texts.associateBy { it.id }
        return TopicSearch.screen(topic, all, sought.meaning, ask).filter { it.relevance >= 2 }.mapNotNull { known[it.id] } to sought
    }

    /** Keeps what a step chose, so that the same questions follow after an interruption although the library went on. */
    class Keeper(val library: LocalLibrary, val desk: LocalLibrary.Desk) {
        suspend inline fun <reified T> get(name: String, make: () -> T): T {
            library.answer(name, desk)?.let { decodeOrNull<T>(it) }?.let { return it }
            val value = make()
            // Who stopped it wants nothing of it to stay.
            currentCoroutineContext().ensureActive()
            library.keepAnswer(json.encodeToString(value), name, desk)
            return value
        }

        suspend fun has(name: String) = library.answer(name, desk) != null
        suspend fun accounts(articles: List<String>, states: Map<String, LocalLibrary.State>): Set<String> = get("accounts") { library.accounts(articles, states) }
    }

    private companion object {
        const val DAY = 86_400L
        const val SIDES = "sides"
        const val TOO_FEW_TAGGED = "这个主题下不到${ArticleTags.LEAST}篇，先不写综述。"
        const val TOO_FEW = "综合小结至少要选2篇有正文的文章，报告和简报不算。"
    }
}
