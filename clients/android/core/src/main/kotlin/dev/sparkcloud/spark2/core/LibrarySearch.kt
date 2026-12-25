package dev.sparkcloud.spark2.core

import java.text.Normalizer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Where the words of a search stand. The names are those of the other clients. */
@Serializable
data class ShelfHit(val id: String, val place: Place, val excerpt: String, /** The highlight whose words or note were found. */ val mark: String? = null,
                    /** The part of the transcript that holds them. */ val part: Int? = null) {
    @Serializable
    enum class Place {
        @SerialName("body") BODY,
        @SerialName("note") NOTE,
        @SerialName("quote") QUOTE,
        @SerialName("reflection") REFLECTION,
        @SerialName("transcript") TRANSCRIPT,
        @SerialName("tag") TAG,
    }
}

/** The words that a person looks for. Neither their case nor their width counts. The rules are those of `LibrarySearch.swift`. */
class SearchWords(text: String) {
    val text = Normalizer.normalize(line(text), Normalizer.Form.NFC)
    private val folded = folded(this.text)
    private val bare = bare(this.text)

    val isEmpty get() = text.isEmpty()

    /** Where they stand, in the halves that Kotlin counts. */
    fun ranges(whole: String): List<IntRange> {
        if (isEmpty) return emptyList()
        val low = folded(whole)
        return generateSequence(low.indexOf(folded)) { low.indexOf(folded, it + folded.length) }.takeWhile { it >= 0 }.map { it until it + folded.length }.toList()
    }

    fun stand(whole: String) = !isEmpty && folded in folded(whole)

    /** False when the words cannot be in this article, which is quick to tell for most of them. */
    private fun mayStand(body: String): Boolean =
        // A link may begin or end inside the words, and then its address stands between them.
        bare in bare(body) || "](" in body && bare in bare(body, skipsLinks = true)

    /** The same for a transcript as it lies in its file, where some marks are written in another way. */
    internal fun mayStandInFile(data: String) = bare.any { it == '"' || it == '\\' } || bare in bare(data)

    /** The words with some of what stands around them, as in Spark 1.0. Null when they are not in the text as it is read. */
    fun excerpt(whole: String): String? {
        val line = line(composed(whole))
        val place = if (isEmpty) -1 else folded(line).indexOf(folded)
        if (place < 0) return null
        val end = place + folded.length
        val from = line.offsetByCodePoints(place, -minOf(30, line.codePointCount(0, place)))
        val to = line.offsetByCodePoints(end, minOf(50, line.codePointCount(end, line.length)))
        return (if (from > 0) "…" else "") + line.substring(from, to) + if (to < line.length) "…" else ""
    }

    /** Null when the words are not there. Empty when they stand only in what nobody sees, such as an address. */
    internal fun excerptOfArticle(whole: String): String? {
        val body = composed(whole)
        if (isEmpty || !mayStand(body)) return null
        var isThere = false
        for (part in SparkText.paragraphs(body)) {
            if (part == LocalLibrary.PLACEHOLDER || part == LocalLibrary.UNREAD) continue
            val isHere = stand(part)
            isThere = isThere || isHere
            // Marks may stand in the middle of the words.
            if (!isHere && part.none { it in "*_`~[<\\\n\u00a0" }) continue
            excerpt(part.split('\n').joinToString(" ") { line -> ArticleText.plain(line).trim { it in "#>-*| " } })?.let { return it }
        }
        return if (isThere) "" else null
    }

    private companion object {
        fun composed(text: String) = if (Normalizer.isNormalized(text, Normalizer.Form.NFC)) text else Normalizer.normalize(text, Normalizer.Form.NFC)

        fun line(text: String): String {
            val result = StringBuilder(text.length)
            for (char in text) if (!char.isWhitespace()) result.append(char) else if (result.isNotEmpty() && !result.endsWith(' ')) result.append(' ')
            return result.trimEnd().toString()
        }

        private fun low(char: Char): Char = when (char) {
            in '\uFF01'..'\uFF5E' -> (char - 0xFEE0).lowercaseChar()
            '\u3000', '\u00a0' -> ' '
            in 'A'..'Z' -> char + 32
            in '\u0000'..'\u007F', in '\u3400'..'\u9FFF' -> char
            else -> char.lowercaseChar()
        }

        /** Every letter keeps its place. */
        fun folded(text: String) = String(CharArray(text.length) { low(text[it]) })

        /** Without the marks that may stand inside the words. Every space is one space. */
        fun bare(text: String, skipsLinks: Boolean = false): String {
            val result = StringBuilder(text.length)
            // No address ends before this place, so nobody needs to look for its end again.
            var open = 0
            var place = 0
            while (place < text.length) {
                var char = text[place]
                if (skipsLinks && char == ']' && place >= open && text.getOrNull(place + 1) == '(') {
                    // To the end of the address, which stays on its line. Inside of angle brackets it may have round ones of its own.
                    val isAngled = text.getOrNull(place + 2) == '<'
                    var end = place + 2
                    while (end < text.length && (text[end] != ')' || isAngled && text[end - 1] != '>') && text[end] != '\n') end += 1
                    if (end < text.length && text[end] == ')') { place = end + 1; continue }
                    open = end
                }
                if (char == '<' && text.startsWith("<br", place, ignoreCase = true)) {
                    // A line break of a web page.
                    val end = (place + 3..place + 5).firstOrNull { text.getOrNull(it) == '>' }
                    if (end != null) { char = ' '; place = end }
                }
                place += 1
                // A wide mark counts as the narrow one here too.
                if (low(char) in "*_`~\\#>-|" || skipsLinks && (char == '[' || char == ']')) continue
                if (char.isWhitespace()) { if (!result.endsWith(' ')) result.append(' ') } else result.append(low(char))
            }
            return result.toString()
        }
    }
}

/** What the person wrote. The marked words themselves come after the text, where they stand as well. */
internal fun LocalLibrary.State.written(words: SearchWords, id: String): ShelfHit? =
    words.excerpt(reflection)?.let { ShelfHit(id, ShelfHit.Place.REFLECTION, it) }
        ?: marks.firstNotNullOfOrNull { mark -> words.excerpt(mark.note)?.let { ShelfHit(id, ShelfHit.Place.NOTE, it, mark.id) } }

internal fun LocalLibrary.State.quote(words: SearchWords, id: String): ShelfHit? =
    marks.firstNotNullOfOrNull { mark -> words.excerpt(mark.quote)?.let { ShelfHit(id, ShelfHit.Place.QUOTE, it, mark.id) } }

/** Highlights cannot stand in code, but words of a search can. */
internal fun ArticleBlock.holds(words: SearchWords): Boolean = when (val kind = kind) {
    is ArticleBlock.Kind.Code -> words.excerpt(kind.text) != null
    is ArticleBlock.Kind.Formula -> words.excerpt(kind.text) != null
    is ArticleBlock.Kind.Image -> words.excerpt(kind.alt) != null
    else -> kind is ArticleBlock.Kind.Table && kind.header.any { words.excerpt(ArticleText.plain(it)) != null } ||
        Passage.all(listOf(this)).any { words.excerpt(ArticleText.plain(it.source)) != null }
}

internal fun LocalLibrary.State.tagged(words: SearchWords, id: String): ShelfHit? = tags.firstNotNullOfOrNull { tag -> words.excerpt(tag)?.let { ShelfHit(id, ShelfHit.Place.TAG, it) } }
