package dev.sparkcloud.spark2.core

import java.util.BitSet

/**
 * Finds the place of words on the screen in the Markdown of their paragraph, and the other way round.
 *
 * The parser does not remember where a character came from, and many rules change the text on its way to the screen.
 * So this asks the parser itself: it puts a character that no text contains at one place of the source and looks where
 * it comes out. A place where that changes anything else, such as inside `**` or an address, does not count.
 */
internal class SourceMap private constructor(private val source: IntArray, private val texts: List<String>,
                                             /** Texts at the start that the article leaves out, because they repeat its title. */ private val skipped: Int) {
    /** A text of the paragraph and a character in it. */
    private data class Place(val leaf: Int, val offset: Int) : Comparable<Place> {
        override fun compareTo(other: Place) = compareValuesBy(this, other, { it.leaf }, { it.offset })
    }

    class Range(val start: Int, val end: Int)
    class Shown(val leaf: Int, val start: Int, val end: Int)

    private val known = arrayOfNulls<IntArray>(texts.size)
    private val asked = HashMap<Int, Place?>()

    /** Places inside addresses. Nothing there reaches the screen, and asking about every letter of them takes most of the time. */
    private val silent by lazy {
        val shown = texts.indices.map { words(it).let { words -> words.text(0, words.size) } }
        val result = BitSet()
        var index = 0
        while (index + 1 < source.size) {
            if (source[index] != ']'.code || source[index + 1] != '('.code) { index += 1; continue }
            val start = index + 2
            var end = start
            while (end < source.size && source[end] !in STOPS) end += 1
            if (end >= source.size || source[end] != ')'.code || end - start < 8) { index = start; continue }
            // One that stands in the text itself, such as inside code, is no address.
            val address = source.text(start, end)
            if (shown.none { address in it }) result.set(start + 1, end)
            index = end
        }
        result
    }

    private fun words(leaf: Int): IntArray = known[leaf] ?: ArticleText.plain(texts[leaf]).points().also { known[leaf] = it }

    /** What stands on the screen right after this place of the source. */
    private fun place(position: Int): Place? {
        if (position in asked) return asked[position]
        if (silent[position] || asked.size >= LIMIT) return null
        return ask(position).also { asked[position] = it }
    }

    private fun ask(position: Int): Place? {
        val found = texts(source.text(0, position) + PROBE + source.text(position, source.size))
        val leaf = found.indexOfFirst { PROBE in it }
        if (found.size != texts.size || leaf < skipped || found.indices.any { it != leaf && found[it] != texts[it] }) return null
        val words = ArticleText.plain(found[leaf])
        val at = words.indexOf(PROBE)
        if (at < 0) return null
        return if (words.removeRange(at, at + 1).points().contentEquals(words(leaf))) Place(leaf, words.codePointCount(0, at)) else null
    }

    /** The first place of the source that counts and fits. They come in the order of the screen. */
    private fun first(fits: (Place) -> Boolean): Int? {
        var low = 0
        var high = source.size + 1
        var best: Int? = null
        while (low < high) {
            val middle = (low + high) / 2
            var next = middle
            while (next < high && place(next) == null) next += 1
            when {
                next == high -> high = middle
                fits(place(next)!!) -> { best = next; high = middle }
                else -> low = next + 1
            }
        }
        return best
    }

    private fun last(before: Int): Int? = (minOf(before, source.size + 1) - 1 downTo 0).firstOrNull { place(it) != null }

    /** Where words of one text stand in the Markdown. */
    fun source(leaf: Int, from: Int, to: Int): Range? {
        val text = leaf + skipped
        if (text !in texts.indices || from < 0 || from >= to || to > words(text).size) return null
        val start = Place(text, from)
        val end = Place(text, to)
        val wanted = words(text).copyOfRange(from, to)
        // Most words have no marks inside.
        var tries = 0
        for (at in 0..source.size - wanted.size) {
            if (wanted.indices.any { source[at + it] != wanted[it] }) continue
            if (place(at) == start && place(at + wanted.size) == end) return kept(at, at + wanted.size)
            tries += 1
            if (tries == 30) break
        }
        val outerStart = first { it >= start }?.takeIf { place(it) == start } ?: return null
        val innerStart = last(first { it > start } ?: (source.size + 1))?.takeIf { place(it) == start } ?: return null
        val innerEnd = first { it >= end }?.takeIf { place(it) == end } ?: return null
        val outerEnd = last(first { it > end } ?: (source.size + 1))?.takeIf { place(it) == end } ?: return null
        if (innerStart >= innerEnd) return null
        // Prefer a quote that reads the same by itself, so that no half of a `**` is left over.
        val words = wanted.text(0, wanted.size)
        for ((low, high) in listOf(innerStart to innerEnd, innerStart to outerEnd, outerStart to innerEnd, outerStart to outerEnd)) {
            if (ArticleText.plain(source.text(low, high)) == words) return kept(low, high)
        }
        return kept(innerStart, innerEnd)
    }

    private fun kept(start: Int, end: Int) = if (quote(start, end) == null) null else Range(start, end)

    fun quote(start: Int, end: Int): String? {
        if (start < 0 || end > source.size || end - start !in 1..5000) return null
        return source.text(start, end).takeIf(SparkText::hasVisibleText)
    }

    /** Which words of which texts the screen shows for a part of the Markdown. */
    fun shown(start: Int, end: Int): List<Shown> {
        if (start < 0 || end > source.size) return emptyList()
        val from = (start until end).firstOrNull { place(it) != null } ?: return emptyList()
        val to = last(end + 1)?.takeIf { it > from } ?: return emptyList()
        val first = place(from)!!
        val last = place(to)!!
        return (first.leaf..last.leaf).mapNotNull { leaf ->
            val low = if (leaf == first.leaf) first.offset else 0
            val high = if (leaf == last.leaf) last.offset else words(leaf).size
            if (low < high) Shown(leaf - skipped, low, high) else null
        }
    }

    companion object {
        private const val PROBE = "\uE00F"
        private val STOPS = "()<> \t\n".map { it.code }.toSet()
        /** Enough for a long paragraph full of addresses. One that needs more stays unmapped instead of holding the phone. */
        private const val LIMIT = 4000

        private fun texts(paragraph: String) = Passage.all(ArticleBlock.parse(paragraph)).map { SparkText.nfc(it.source) }

        /** Null when the paragraph reads differently by itself, such as inside a block of code. */
        fun of(paragraph: String, expected: List<String>): SourceMap? {
            val clean = SparkText.nfc(paragraph)
            val found = texts(clean)
            if (expected.isEmpty() || found.size < expected.size || PROBE in clean || found.takeLast(expected.size) != expected.map(SparkText::nfc)) return null
            return SourceMap(clean.points(), found, found.size - expected.size)
        }
    }
}

/** Leads from exact marks, whose places count the stored Markdown, to the words on a screen, and back. */
internal class MarkPlaces(private val texts: Map<ReadingSection, List<String>>, blocks: Map<ReadingSection, List<ArticleBlock>>) {
    /** Where words stand in the stored text, counted in the characters of the composed paragraph. */
    class Source(val paragraph: Int, val start: Int, val end: Int, val quote: String)

    private val passages = blocks.mapValues { (_, all) -> Passage.all(all).groupBy { it.paragraph } }
    /** What was found out about paragraphs, because asking the parser takes time. */
    private val maps = HashMap<Pair<ReadingSection, Int>, SourceMap?>()

    private fun map(section: ReadingSection, paragraph: Int): SourceMap? = maps.getOrPut(section to paragraph) {
        texts[section]?.getOrNull(paragraph)?.let { text -> passages[section]?.get(paragraph)?.let { SourceMap.of(text, it.map(Passage::source)) } }
    }

    fun shown(marks: Map<String, ExactMark>): Map<String, Spot> = marks.mapNotNull { (name, mark) ->
        if (!mark.isPlaced) return@mapNotNull null
        val all = passages[mark.section]?.get(mark.paragraph!!) ?: return@mapNotNull null
        val spots = map(mark.section, mark.paragraph!!)?.shown(mark.start!!, mark.end!!).orEmpty().mapNotNull { part ->
            val passage = all.getOrNull(part.leaf) ?: return@mapNotNull null
            val words = ArticleText.plain(passage.source).points()
            if (part.end > words.size) null else Spot(passage.path, part.start, part.end, words.text(part.start, part.end), part.leaf)
        }
        spots.firstOrNull()?.let { name to it.copy(more = spots.drop(1)) }
    }.toMap()

    /** The Markdown of a highlight, whose parts are words in texts of the same paragraph. */
    fun source(section: ReadingSection, spot: Spot): Source? {
        val (number, all) = passages[section]?.entries?.firstOrNull { (_, all) -> all.any { it.path == spot.path } } ?: return null
        val map = map(section, number) ?: return null
        val ranges = spot.all.map { part -> map.source(all.indexOfFirst { it.path == part.path }.takeIf { it >= 0 } ?: return null, part.start, part.end) ?: return null }
        val start = ranges.minOf { it.start }
        val end = ranges.maxOf { it.end }
        return map.quote(start, end)?.let { Source(number, start, end, it) }
    }
}
