package dev.sparkcloud.spark2.core

/**
 * Puts a Chinese translation below every paragraph of an article. The rules are those of `ArticleTranslation.swift`.
 * Pictures, code, tables and formulas stay as they are, and so does every original.
 */
internal object ArticleTranslation {
    const val BATCH = 6000

    fun prompt(numbered: String, language: String) = Prompts.fill(Prompts.translateArticle, "lang_name" to language, "numbered_paragraphs" to numbered)

    class Piece(
        val original: String,
        /** The empty lines after it. */
        var gap: String = "",
        /** 「## 」, 「- 」 or 「1. 」, which the translation begins with too. */
        val marker: String = "",
        /** What a model is asked about. Empty for what is not translated. */
        val source: String = "",
    ) {
        /** The translation that stands below it already, with its own empty lines. */
        var isTranslated = false
        val wants get() = source.isNotEmpty() && !isTranslated
        val whole get() = original + gap
    }

    private val ITEM = Regex("[-*+] |\\d{1,3}[.)] ")
    private val MARKER = Regex("#{1,6} |[-*+] |\\d{1,3}[.)] ")
    private val WORD = Regex("\\p{L}{2}")
    private val ADDRESS = Regex("https?://\\S+|<https?://[^>\\s]+>")
    /** What begins like this is a picture, code, a table, a formula, a remark for nobody or a footnote. */
    private val KEPT = listOf("![", "```", "~~~", "|", "$$", "\\[", "<!--", "[^")

    private fun isHan(letter: Int) = letter in 0x4E00..0x9FFF
    private fun isKana(letter: Int) = letter in 0x3040..0x30FF
    private fun letters(text: String) = text.codePoints().filter(Character::isAlphabetic).toArray()

    /** Mostly other letters than Chinese ones, or Japanese. A Chinese paragraph needs no translation, and a quote below it is a quote. */
    private fun isForeign(text: String) = letters(text).let { all -> all.count(::isHan) * 5 <= all.size || all.any(::isKana) }
    private fun isJapanese(text: String) = letters(text).let { all -> all.count(::isKana) * 5 > all.size }

    /** Whether it would be known again as the translation of this piece. Otherwise the next try would pay for it again, and add another one. */
    fun fits(translation: String, piece: Piece) = isTranslation("> " + piece.marker + translation, piece)

    /** The answer of a model as it goes into the article, or null. With `settles`, a name or another short line that
     *  the model leaves in its own language stands for itself. Otherwise every later try would end at the same line. */
    fun usable(answer: String, piece: Piece, settles: Boolean = false): String? {
        val isHeading = piece.marker.startsWith("#")
        // A heading with a full stop at its end is a good one without it.
        val text = answer.trim().let { if (isHeading) it.trimEnd('。') else it }
        val isHeadingOfSentences = isHeading && piece.source.trimEnd('.', '!', '?', ' ').contains(Regex("[.!?] "))
        val isPlausible = TranslationRule.plausible(piece.source, if (isHeadingOfSentences) text.replace("。", "") else text, isHeading)
        if (text.isNotEmpty() && isPlausible && fits(text, piece)) return SpeechScript.chinesePunctuation(text)
        val isLeft = settles && text.isNotEmpty() && piece.source.length <= SHORT && '\n' !in piece.source && text.none { isHan(it.code) }
        return piece.source.takeIf { isLeft && fits(it, piece) }
    }
    private const val SHORT = 80

    /** Whether a quote can be the translation of what stands above it: it has Chinese words, or it says the same letters, such as a name. */
    private fun isTranslation(quote: String, piece: Piece): Boolean {
        // A quote in Japanese belongs to the article.
        if (quote.any { isHan(it.code) || it in '\u3400'..'\u4DBF' }) return !isJapanese(quote)
        fun plain(text: String) = text.lowercase().filter { it in 'a'..'z' || it in '0'..'9' }
        val own = plain(quote.drop(2))
        return own.any { it in 'a'..'z' } && (own == plain(piece.source) || own == plain(piece.marker + piece.source))
    }

    /** The text in parts that make up the whole of it again when they are joined, except that every line ends in the same way. */
    fun pieces(whole: String): List<Piece> {
        val pieces = mutableListOf<Piece>()
        val block = mutableListOf<String>()
        var fence: String? = null
        fun add(original: String, gap: String) {
            val bare = original.trim()
            pieces.lastOrNull()?.let { last ->
                if (bare.startsWith("> ") && last.wants && isTranslation(bare, last)) {
                    last.isTranslated = true
                    pieces += Piece(original, gap)
                    return
                }
            }
            val isKept = fence != null || KEPT.any(bare::startsWith) || original.startsWith("    ") || original.startsWith("\t") ||
                !WORD.containsMatchIn(bare) || !isForeign(bare) || ArticleFacts.isFact(bare) || TranslationRule.isStageCue(bare) || ADDRESS.matches(bare)
            if (isKept) { pieces += Piece(original, gap); return }
            val line = bare.removePrefix("> ")
            val marker = MARKER.matchAt(line, 0)?.value.orEmpty()
            pieces += Piece(original, gap, marker, line.substring(marker.length))
        }
        fun close(gap: String) {
            if (block.isEmpty()) {
                if (pieces.isNotEmpty()) pieces.last().gap += gap else if (gap.isNotEmpty()) pieces += Piece("", gap)
                return
            }
            // The items of a list stand on lines of their own, and each gets its own translation.
            val isList = block.size > 1 && block.all { ITEM.matchesAt(it, 0) }
            if (isList) block.dropLast(1).forEach { add(it, "\n") }
            add(if (isList) block.last() else block.joinToString("\n"), gap)
            block.clear()
        }
        val lines = whole.replace("\r\n", "\n").split("\n")
        for ((place, line) in lines.withIndex()) {
            val bare = line.trim()
            val end = if (place + 1 < lines.size) "\n" else ""
            val open = fence
            if (open != null) {
                block += line
                if (bare.startsWith(open) && bare.all { it == open[0] }) { close(end); fence = null }
            } else if ((bare.startsWith("```") || bare.startsWith("~~~")) && "```" !in bare.drop(3)) {
                if (block.isNotEmpty()) close("\n")
                // Only as many marks end it, so that code can show shorter ones.
                fence = bare.takeWhile { it == bare[0] }
                block += line
            } else if (bare.isEmpty()) {
                // The line break before it belongs to the gap.
                close((if (block.isEmpty()) "" else "\n") + line + end)
            } else block += line
        }
        close("")
        return pieces
    }

    /** How many paragraphs have no translation yet. */
    fun missing(text: String) = pieces(text).count { it.wants }

    /** The same text with translations, which are named by the places of their pieces. */
    fun joined(pieces: List<Piece>, translations: Map<Int, String>): String = pieces.withIndex().joinToString("") { (place, piece) ->
        val words = translations[place]?.trim().orEmpty()
        if (words.isEmpty()) return@joinToString piece.whole
        val quote = "> " + piece.marker + words.replace("<!--", "< !--").lines().joinToString("\n> ")
        // Without an empty line the next item would become a part of the quote.
        val gap = if (place + 1 < pieces.size && piece.gap.count { it == '\n' } < 2) "\n\n" else piece.gap
        piece.original + "\n\n" + quote + gap
    }

    /** The article without the translations below its paragraphs. A model gets every sentence once. */
    fun original(text: String): String {
        if ("\n> " !in text) return text
        val pieces = pieces(text)
        return pieces.filterIndexed { place, _ -> place == 0 || !pieces[place - 1].isTranslated }.joinToString("") { it.whole }
    }
}
