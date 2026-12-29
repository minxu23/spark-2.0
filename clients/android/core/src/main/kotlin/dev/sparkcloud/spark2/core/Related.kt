package dev.sparkcloud.spark2.core

import java.text.BreakIterator
import java.util.Locale
import kotlin.math.ln
import kotlinx.serialization.Serializable

/** An article about the same thing, and the words that say so. */
data class Kin(val item: ShelfItem, val words: List<String>)

/**
 * Finds articles about the same things by the words they share. No model reads them.
 * Local matching follows the mobile word boundaries. Service results keep their ordering, with filtered display reasons.
 */
internal object Related {
    class Text(val id: String, val title: String, val opening: String)

    /** What a service answers. The words stand beside the fields of a row. */
    @Serializable
    class Answer(val items: List<Row>)
    @Serializable
    class Row(val kind: ResourceKind, val id: String, val title: String, val rev: Int, val updated: Long, val category: String? = null, val source: String? = null, val summary: String? = null,
              val read: Boolean? = null, val owner: String? = null, val words: List<String> = emptyList()) {
        val kin get() = Kin(ShelfItem(kind, id, title, rev, updated, category, source, summary, read, owner = owner), words.filter(::useful).map(String::trim).distinct().take(2))
    }

    const val MOST = 3
    /** The newest ones that are looked at. */
    const val COMPARED = 1000

    fun find(focus: Text, others: List<Text>, most: Int = MOST, wordBoundaries: (String) -> Set<Int> = ::boundaries): List<Pair<String, List<String>>> {
        val heading = cleaned(focus.title)
        val own = heading + "\n" + cleaned(focus.opening)
        val latin = latin(own)
        val title = terms(heading)
        val names = others.joinToString("\n") { it.title }.lowercase()
        val terms = terms(own).filter { (it in title || it in names) && it.replace(EMPTY, "").isNotEmpty() }.take(300)
        val chinese = terms.filter { isChinese(it) }
        val known = terms.associateWithTo(LinkedHashMap()) { 0 }

        class Compared(val one: Text, val text: String, val latin: Set<String>, val hits: List<String>)
        val compared = others.map { one ->
            val text = cleaned(one.title) + "\n" + cleaned(one.opening)
            val words = latin(text)
            Compared(one, text, words, chinese.filter { it in text } + words.filter { it in known }).also { found -> found.hits.forEach { known[it] = known.getValue(it) + 1 } }
        }
        // What much of the library says is no sign of a common subject. A word of the title may be more frequent.
        val rare = known.filter { (term, count) -> count in 1..maxOf(8, others.size / (if (term in title) 3 else 10)) }
            .mapValues { (term, count) -> (if (term in title) 2 else 1) * ln(1 + others.size.toDouble() / count) }
        val focusBoundaries by lazy { wordBoundaries(own) }
        return compared.mapNotNull { found ->
            if (found.hits.none { it in rare }) return@mapNotNull null
            val name = cleaned(found.one.title)
            val candidateBoundaries by lazy { wordBoundaries(found.text) }
            val weight = LinkedHashMap<String, Double>()
            for (word in (shared(heading, found.text, found.latin) + shared(name, own, latin)).distinct()) if (tells(word, heading, name)) {
                if (isChinese(word) && (!bounded(word, own, focusBoundaries) ||
                        !bounded(word, found.text, candidateBoundaries))) continue
                val value = rare.entries.sumOf { (term, value) -> if (if (isChinese(word)) term in word else term == word) value else 0.0 }
                if (value > 0) weight[word] = value
            }
            // A piece of a longer shared word says nothing more.
            val words = weight.keys.filter { word -> weight.keys.none { it != word && word in it } }.sortedByDescending { weight[it] }
            if (words.isEmpty()) null else Triple(words.sumOf { weight.getValue(it) }, found.one.id, words.take(2).map { reason(it, own, found.text, focus.title, found.one.title) }.distinct())
        }.sortedByDescending { it.first }.take(most).map { it.second to it.third }
    }

    fun useful(value: String): Boolean {
        val term = value.trim().lowercase()
        return term.isNotEmpty() && '/' !in term && term !in FRAGMENTS &&
            !term.endsWith("之") && !term.endsWith("最") && !MONEY.matches(term.replace(" ", "")) && !PRICE.matches(term) && !DOMAIN.matches(term) && !DOMAIN_LABEL.matches(term)
    }

    private fun cleaned(text: String) = DOMAIN.replace(ADDRESS.replace(text.lowercase(), " "), " ")

    fun boundaries(text: String): Set<Int> {
        val words = BreakIterator.getWordInstance(Locale.SIMPLIFIED_CHINESE)
        words.setText(text)
        return generateSequence(words.first()) { words.next().takeUnless { it == BreakIterator.DONE } }.toSet()
    }

    private fun bounded(word: String, text: String, boundaries: Set<Int>): Boolean {
        var at = text.indexOf(word)
        while (at >= 0) {
            if (at in boundaries && at + word.length in boundaries) return true
            at = text.indexOf(word, at + 1)
        }
        return false
    }

    private fun reason(word: String, own: String, other: String, firstTitle: String, secondTitle: String): String {
        if (!isChinese(word)) for (suffix in listOf("labs", "research", "technologies")) {
            val phrase = Regex("(?<![\\p{L}\\p{N}])" + Regex.escape("$word $suffix") + "(?![\\p{L}\\p{N}])", RegexOption.IGNORE_CASE)
            if (phrase.containsMatchIn(own) && phrase.containsMatchIn(other)) {
                for (title in listOf(firstTitle, secondTitle)) {
                    val match = phrase.find(title) ?: continue
                    val prefix = Regex("""(?:[A-Z][a-zA-Z0-9-]+ ){0,2}$""").find(title.substring(0, match.range.first))?.value.orEmpty()
                    val fullName = prefix + match.value
                    if (fullName.lowercase() in own && fullName.lowercase() in other) return fullName
                    return match.value
                }
            }
        }
        return if (word.length <= 24) word else word.take(24) + "…"
    }

    private val FRAGMENTS = setOf("lab", "labs", "inc", "ltd", "com", "www", "之父")
    private val MONEY = Regex("""(?:[\d.,]+)?[千万亿]*(?:美元|人民币|元|欧元|港元|英镑|日元|%|％)""")
    private val PRICE = Regex("""(?:[$€£¥]\s*[\d.,]+(?:\s*(?:million|billion|[kmb]))?|[\d.,]+\s*(?:usd|eur|cny|rmb))""")
    private val DOMAIN_LABEL = Regex("""(?:[\p{L}\p{N}-]+\.)+[a-z]{2,15}""")
    private val DOMAIN = Regex("""(?:[a-z0-9-]+\.)+(?:com|cn|net|org|io|ai|co|dev|app)(?![a-z0-9-])(?:/[^\s]*)?""")

    private fun isChinese(word: String) = word[0] in '\u3400'..'\u9fff'
    private fun latin(text: String): Set<String> = WORDS.findAll(text).map { it.value }.filter { !isChinese(it) }.map { it.trimEnd('.', '-') }.filter { it.length > 2 && it !in COMMON }.toSet()
    /** The runs of Chinese characters. They are split into pairs, because Chinese has no spaces to split at. */
    private fun runs(text: String) = WORDS.findAll(text).map { it.value }.filter { isChinese(it) }.toList()
    private fun terms(text: String): Set<String> = LinkedHashSet<String>().also { all ->
        all += latin(text).sorted()
        runs(text).forEach { run -> (0 until run.length - 1).forEach { all += run.substring(it, it + 2) } }
    }

    /** The longest pieces of this text that the other one has too. */
    private fun shared(text: String, other: String, latin: Set<String>): List<String> {
        val words = (latin(text) intersect latin).sorted().toMutableList()
        for (run in runs(text)) {
            var start = 0
            while (start < run.length - 1) {
                var end = start + 2
                while (end <= run.length && run.substring(start, end) in other) end += 1
                val size = end - 1 - start
                if (size > 1) words += run.substring(start, end - 1).let { if (size > 2) it.replace(EDGES, "") else it }
                start = maxOf(end - 1, start + 1)
            }
        }
        return words
    }

    /** Whether a word from one of the titles, which the other article has too, names a subject. */
    private fun tells(word: String, heading: String, title: String): Boolean {
        if (!useful(word)) return false
        if (word.isEmpty()) return false
        if (!isChinese(word)) return true
        val left = word.replace(EMPTY, "").length
        // A short word is often chance, unless both are named after it.
        return left > 0 && (left > 1 && word.length > 2 || word in heading && word in title)
    }

    // Words that say nothing about a subject.
    private val COMMON = """
        a able about above across actually after again against ago all almost alone along already also although always am among
        an and another any anyone anything are around as ask at available away back based be became because become been before began behind being below
        best better between big both but by call called came can cannot case change come could day days did different do does doing done down during
        each early easy either else end enough especially even ever every everyone everything example far few find first five following for found four
        from full further gave general get getting give given go goes going good got great had half hard has have having he help her here high him his
        how however if important in include including inside instead into is it its itself just keep kind know known large last late later least less let
        like likely little long longer look looking lot low made main make makes making many may maybe me mean means might more most much multiple must my
        near need needs never new next no nor not nothing now number of off often old on once one only onto open or other others our out outside over own
        part people per perhaps place point possible put quite rather read real really recent right run said same say says second see seem seems seen
        set several she should show shows simple simply since six small so some someone something sometimes soon start still such take taken takes ten
        than that the their them themselves then there therefore these they thing things think this those though three through thus time times to today
        together too took top toward towards try trying turn two under until up upon us use used useful using usually various version very via want wants
        was way ways we week weeks well went were what whatever when where whether which while who whole whose why will with within without work works
        would year years yes yet you your yours don doesn didn isn aren wasn weren won wouldn couldn shouldn hasn haven hadn ain
        article episode podcast interview review newsletter conversation daily weekly
    """.trim().split(Regex("\\s+")).toSet()
    private val EMPTY = Regex("""
        我们 你们 他们 它们 自己 大家 可以 一个 一些 一种 一样 一直 这个 这些 这种 这样 这里 那个 那些 那样
        什么 怎么 怎样 如何 为何 为什么 因为 所以 但是 不过 而且 或者 以及 如果 虽然 然后 还是 只是 就是 不是 没有 已经 正在 开始 通过 进行 需要 可能 应该 非常
        比较 更多 很多 其他 其中 之后 之前 时候 今天 昨天 今年 去年 目前 现在 最近 关于 对于 由于 问题 认为 表示 使用 提到 内容 文章 第一 第二 第三 是否
        公司 市场 增长 下降 公布 发布 超过 影响 预期 报告 持续 提高 提升 达到 继续 成为 出现 带来 包括 主要 重要 不同 相关 情况 方面 方式 工作 发展
        未来 时间 部分 其实 觉得 知道 看到 一次 两个 三个 每天 每年 几个 同时 之间 左右 以上 以下 以来 仍然 不会 不能 不要 只有 只要 还有 除了 为了 根据 作为 目的 了解 存在 建议 记录
    """.trim().split(Regex("\\s+")).joinToString("|") + "|[的了是在也都就着吗呢吧这那]")
    private val EDGES = Regex("^[的了]+(?=..)|[的了吗呢吧]+$")
    private val ADDRESS = Regex("(?:https?://|www\\.)[^\\s<>()\u3000-\u9fff]+|data:[^\\s<>()]+")
    /** Words of letters, and runs of Chinese characters. Japanese syllables are left out, because nothing separates words there. */
    private val WORDS = Regex("[\\p{L}&&[^\u3040-\u30ff\u3400-\u9fff]](?:[\\p{L}\\p{N}&&[^\u3040-\u30ff\u3400-\u9fff]]|[.+#-])+|[\u3400-\u9fff]{2,}")
}
