package dev.sparkcloud.spark2.core

import java.util.UUID
import kotlinx.serialization.Serializable

/** Offsets count Unicode characters and not the halves that Java counts, as on every other client. */
internal fun String.points(): IntArray = codePoints().toArray()
internal fun IntArray.text(start: Int, end: Int) = String(this, start, end - start)
/** The first characters of a text that fit, without cutting one in two. */
fun String.firstPoints(count: Int): String = if (codePointCount(0, length) <= count) this else substring(0, offsetByCodePoints(0, count))

/**
 * What stays of [new] when no more than [limit] characters may stand where [old] stood. Only what was put in is cut, never what was there,
 * also when that is too long already, because it came together from two devices.
 */
fun SparkText.fitting(new: String, old: String, limit: Int): String {
    if (new.length <= limit) return new
    val after = new.points()
    val before = old.points()
    val most = maxOf(limit, before.size)
    if (after.size <= most) return new
    var start = 0
    while (start < before.size && before[start] == after[start]) start += 1
    var end = 0
    while (end < before.size - start && before[before.size - 1 - end] == after[after.size - 1 - end]) end += 1
    return after.text(0, most - end) + after.text(after.size - end, after.size)
}

/** Recognizes a passage without keeping its words, so nothing of another person's text has to stay on this phone. */
@Serializable
data class PassageSeal(
    val length: Int,
    /** One byte of a quick sum that can move along a text. The digest decides. The whole sum would spell out a short passage. */
    internal val hint: Int,
    internal val digest: String,
) {
    fun matches(text: IntArray, start: Int): Boolean =
        start >= 0 && start + length <= text.size && digest(text, start, start + length) == digest

    /** Every place in the text where the passage starts. */
    fun places(text: IntArray): List<Int> {
        if (length <= 0 || text.size < length) return emptyList()
        var top = 1L
        repeat(length - 1) { top *= FACTOR }
        var running = 0L
        for (index in 0 until length) running = running * FACTOR + text[index]
        val found = mutableListOf<Int>()
        for (start in 0..text.size - length) {
            if (start > 0) running = (running - text[start - 1] * top) * FACTOR + text[start + length - 1]
            if (hint(running) == hint && matches(text, start)) found += start
        }
        return found
    }

    companion object {
        private const val FACTOR = 1_099_511_628_211L

        private fun hint(sum: Long) = ((sum * -0x61C8_8646_80B5_83EBL) ushr 56).toInt()
        private fun digest(text: IntArray, start: Int, end: Int) = fingerprint(text.text(start, end).toByteArray())

        internal fun of(text: IntArray, start: Int = 0, end: Int = text.size): PassageSeal {
            var sum = 0L
            for (index in start until end) sum = sum * FACTOR + text[index]
            return PassageSeal(end - start, hint(sum), digest(text, start, end))
        }

        fun of(text: String) = of(SparkText.nfc(text).points())
    }
}

/** Words the reader marked, with a note when there is one. */
@Serializable
data class Highlight(
    val id: String = UUID.randomUUID().toString(),
    val section: ReadingSection,
    val paragraph: Int,
    /** Which text of that paragraph, because a list is one paragraph with many items. */
    val leaf: Int,
    /** Counted in the characters the screen shows. */
    val start: Int,
    val seal: PassageSeal,
    /** Kept only for the person's own material. */
    val quote: String? = null,
    val note: String = "",
    /** Unix seconds. */
    val created: Long,
    val updated: Long,
    /** The name on the service, when another client chose it. */
    internal val name: String? = null,
    /** The note as this phone and the service last had it in common. Null until the service has the highlight. */
    internal val agreed: String? = null,
    /** The note of the last attempt, whose reply may have been lost. */
    internal val sent: String? = null,
    /** Two devices changed the note, so both were kept. */
    val doubled: Boolean = false,
    /** The account whose words the note has, in the library of this phone. They do not go on to another one. */
    internal val origin: String? = null,
) {
    internal val key get() = name ?: id
    val waits get() = agreed != note

    companion object {
        /** As many characters as the service takes for one note. */
        const val NOTE_LIMIT = 2000

        /** Finds the words again. A passage that stands in several places is not guessed. */
        internal fun locate(highlights: List<Highlight>, blocks: List<ArticleBlock>): Map<String, Spot> {
            if (highlights.isEmpty()) return emptyMap()
            val passages = Passage.all(blocks)
            val texts = arrayOfNulls<IntArray>(passages.size)
            fun text(index: Int) = texts[index] ?: ArticleText.plain(passages[index].source).points().also { texts[index] = it }
            fun spot(index: Int, start: Int, length: Int) =
                Spot(passages[index].path, start, start + length, text(index).text(start, start + length))
            val result = mutableMapOf<String, Spot>()
            for (highlight in highlights) {
                val seal = highlight.seal
                if (seal.length <= 0) continue
                val near = passages.indices.filter { passages[it].paragraph == highlight.paragraph }
                val same = near.firstOrNull { passages[it].leaf == highlight.leaf && seal.matches(text(it), highlight.start) }
                if (same != null) {
                    result[highlight.id] = spot(same, highlight.start, seal.length)
                    continue
                }
                for (group in listOf(near, passages.indices.toList())) {
                    val found = group.flatMap { index -> seal.places(text(index)).map { index to it } }
                    if (found.isEmpty()) continue
                    found.singleOrNull()?.let { (index, start) -> result[highlight.id] = spot(index, start, seal.length) }
                    break
                }
            }
            return result
        }
    }
}

/** Where a highlight stands in the text as it is now. */
data class Spot(val path: List<Int>, val start: Int, val end: Int, val quote: String, internal val leaf: Int = 0,
                /** One that another client made can go on in the next texts of its paragraph. */ internal val more: List<Spot> = emptyList()) {
    internal val all get() = listOf(this) + more
}

/** One text on the screen that can be marked: a paragraph, an item, a cell or a line inside a quote. */
internal class Passage(
    /** The block, then the way to the text inside it. */
    val path: List<Int>,
    val paragraph: Int,
    /** The position among the texts of the same paragraph. */
    val leaf: Int,
    val source: String,
) {
    companion object {
        fun all(blocks: List<ArticleBlock>): List<Passage> {
            val result = mutableListOf<Passage>()
            var paragraph = -1
            var leaf = 0
            fun add(path: List<Int>, source: String, number: Int) {
                leaf = if (number == paragraph) leaf + 1 else 0
                paragraph = number
                result += Passage(path, number, leaf, source)
            }
            fun visit(block: ArticleBlock, path: List<Int>, number: Int) {
                when (val kind = block.kind) {
                    is ArticleBlock.Kind.Heading -> add(path, kind.text, number)
                    is ArticleBlock.Kind.Paragraph -> add(path, kind.text, number)
                    is ArticleBlock.Kind.Item -> add(path, kind.text, number)
                    is ArticleBlock.Kind.Footnote -> add(path, kind.text, number)
                    is ArticleBlock.Kind.Quote -> kind.blocks.forEachIndexed { index, inner -> visit(inner, path + index, number) }
                    is ArticleBlock.Kind.Table -> kind.rows.forEachIndexed { row, cells ->
                        cells.forEachIndexed { column, cell -> if (cell.isNotEmpty()) add(path + row + column, cell, number) }
                    }
                    is ArticleBlock.Kind.Code, is ArticleBlock.Kind.Image, is ArticleBlock.Kind.Formula, ArticleBlock.Kind.Rule -> Unit
                }
            }
            blocks.forEachIndexed { index, block -> visit(block, listOf(index), block.paragraph) }
            return result
        }
    }
}
