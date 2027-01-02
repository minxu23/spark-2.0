package dev.sparkcloud.spark2.core

import java.io.ByteArrayOutputStream
import java.text.Normalizer
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** The paragraph rules of `packages/foundation/reading.py`, which every client shares for places and notes. */
object SparkText {
    /** Only choose the separator. Keep names, titles and other supplied text intact. */
    fun spaced(vararg parts: String) = buildString {
        for ((index, part) in parts.withIndex()) {
            val left = lastOrNull() ?: ' '
            val right = part.firstOrNull() ?: ' '
            val tight = left.isDigit() && Character.isIdeographic(right.code) ||
                right.isDigit() && Character.isIdeographic(left.code)
            if (index > 0 && !tight) append(' ')
            append(part)
        }
    }

    /** ECMAScript trim including BOM. Kotlin's `isWhitespace` differs. */
    private fun isEdge(char: Char) = when (char.code) {
        in 0x09..0x0D, 0x20, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF -> true
        else -> false
    }

    fun hasVisibleText(text: String) = !text.all(::isEdge)

    /** Nothing but spaces and marks without a shape, such as the word joiner. */
    fun isUnseen(text: String) = text.all { isEdge(it) || it in '\u200B'..'\u200D' || it == '\u2060' || it == '\u00AD' }

    fun normalizeLineEndings(text: String) = text.replace("\r\n", "\n").replace('\r', '\n')

    /** Composed, as every client counts and compares characters. */
    fun nfc(text: String): String = Normalizer.normalize(normalizeLineEndings(text), Normalizer.Form.NFC)

    /** Splits on blank lines and leaves out pieces without visible text. */
    fun paragraphs(text: String): List<String> =
        normalizeLineEndings(text).split(Regex("\n[ \t]*\n+")).filter(::hasVisibleText)
}

/**
 * One piece of an article, with the number of the paragraph it came from.
 * The numbers are those of [SparkText.paragraphs]. The parser follows `ArticleBlock.swift`, and both read the same samples.
 */
data class ArticleBlock(val paragraph: Int, val kind: Kind) {
    sealed interface Kind {
        data class Heading(val level: Int, val text: String) : Kind
        data class Paragraph(val text: String) : Kind
        data class Item(val text: String, val marker: String, val depth: Int) : Kind
        data class Quote(val blocks: List<ArticleBlock>) : Kind
        data class Code(val text: String) : Kind
        data class Table(val header: List<String>, val rows: List<List<String>>) : Kind
        data class Image(val alt: String, val source: String) : Kind
        data object Rule : Kind
        /** TeX without its delimiters. */
        data class Formula(val text: String) : Kind
        /** What a mark such as `[^1]` in the text refers to. */
        data class Footnote(val label: String, val text: String) : Kind
    }

    companion object {
        fun parse(text: String): List<ArticleBlock> = Parser(0).parse(SparkText.normalizeLineEndings(text))

        /** Leaves out a first heading that only repeats the title above the article. */
        fun parse(text: String, title: String): List<ArticleBlock> {
            val blocks = parse(text)
            val first = blocks.firstOrNull()?.kind as? Kind.Heading ?: return blocks
            return if (first.level == 1 && first.text.trimSpaces() == title.trimSpaces()) blocks.drop(1) else blocks
        }

        private val OUTSIDE = Regex("([A-Za-z][A-Za-z0-9+.-]*:|//|/).*", RegexOption.DOT_MATCHES_ALL)

        /** The attachment a picture names, or null when it lies on the web or outside the document. */
        fun attachment(source: String): String? =
            if (source.matches(OUTSIDE)) null else percentDecoded(source.removePrefix("attachments/"))

        /** The address when it is one the person may open. Nothing else in an article becomes a link. */
        fun webAddress(text: String): String? =
            text.takeIf { it.startsWith("http://", ignoreCase = true) || it.startsWith("https://", ignoreCase = true) }
                ?.takeIf { it.toHttpUrlOrNull() != null }

        fun host(address: String): String? = address.toHttpUrlOrNull()?.host

        /** `URLDecoder` would also turn a plus sign into a space. */
        internal fun percentDecoded(text: String): String {
            if ('%' !in text) return text
            val source = text.toByteArray()
            val bytes = ByteArrayOutputStream()
            var index = 0
            while (index < source.size) {
                if (source[index] == '%'.code.toByte()) {
                    val high = source.getOrNull(index + 1)?.let { Character.digit(it.toInt(), 16) } ?: -1
                    val low = source.getOrNull(index + 2)?.let { Character.digit(it.toInt(), 16) } ?: -1
                    if (high < 0 || low < 0) return text
                    bytes.write(high * 16 + low)
                    index += 3
                } else {
                    bytes.write(source[index].toInt())
                    index += 1
                }
            }
            val decoded = String(bytes.toByteArray(), Charsets.UTF_8)
            return if ('\uFFFD' in decoded && '\uFFFD' !in text) text else decoded
        }
    }

    private class Parser(private val depth: Int) {
        /** `mark` is what ends it. */
        private class Open(val mark: String, val lines: MutableList<String>, val at: Int)

        private val blocks = mutableListOf<ArticleBlock>()
        private var number = 0
        private var start = 0
        private val paragraph = mutableListOf<String>()
        private val quote = mutableListOf<String>()
        private val table = mutableListOf<String>()
        private var item: Kind.Item? = null
        private var note: Kind.Footnote? = null
        /** Further lines of the open item or note. Adding each to the text would copy a long one again and again. */
        private val more = mutableListOf<String>()
        private val indents = mutableListOf<Int>()
        private var comment = false

        private fun add(kind: Kind, at: Int) {
            // Some editors keep an empty line with a mark that nobody sees. It still counts as a paragraph, but it takes no room.
            if (kind is Kind.Paragraph && SparkText.isUnseen(kind.text) || kind is Kind.Quote && kind.blocks.isEmpty()) return
            blocks += ArticleBlock(at, kind)
        }

        private fun flush() {
            item?.let { add(it.copy(text = (listOf(it.text) + more).joinToString("\n")), start) }
            item = null
            note?.let { add(it.copy(text = (listOf(it.text).filter(String::isNotEmpty) + more).joinToString("\n")), start) }
            note = null
            more.clear()
            if (paragraph.isNotEmpty()) {
                add(Kind.Paragraph(paragraph.joinToString("\n")), start)
                paragraph.clear()
            }
            if (quote.isNotEmpty()) {
                // Each level calls this parser again, so a line made only of ">" must not decide how deep that goes.
                val text = quote.joinToString("\n")
                add(if (depth < 6) Kind.Quote(Parser(depth + 1).parse(text)) else Kind.Paragraph(text), start)
                quote.clear()
            }
            if (table.isNotEmpty()) {
                if (table.size >= 2 && cells(table[1]).all(TABLE_CELL::matches)) {
                    add(Kind.Table(cells(table[0]), table.drop(2).map(::cells)), start)
                } else {
                    add(Kind.Paragraph(table.joinToString("\n")), start)
                }
                table.clear()
            }
        }

        fun parse(text: String): List<ArticleBlock> {
            val lines = text.split("\n")
            val end = if (lines.first() == "---") lines.drop(1).indexOf("---") else -1
            val skip = if (end >= 0) end + 2 else 0
            var fence: Open? = null
            var formula: Open? = null
            var visible = false

            for ((index, raw) in lines.withIndex()) {
                // Paragraphs are counted on the text as it is stored, whatever is left out below.
                if (raw.all { it == ' ' || it == '\t' }) {
                    if (visible) number += 1
                    visible = false
                } else if (SparkText.hasVisibleText(raw)) {
                    visible = true
                }
                if (index < skip) continue
                val code = fence
                if (code != null) {
                    if (raw.trimSpaces().startsWith(code.mark)) {
                        add(Kind.Code(code.lines.joinToString("\n")), code.at)
                        fence = null
                    } else {
                        code.lines += raw
                    }
                    continue
                }
                val open = formula
                if (open != null) {
                    open.lines += raw
                    if (open.mark in raw) {
                        val whole = open.lines.joinToString("\n")
                        add(ArticleText.wholeFormula(whole)?.let(Kind::Formula) ?: Kind.Code(whole), open.at)
                        formula = null
                    }
                    continue
                }
                val shown = uncommented(raw)
                val line = shown.trimSpaces()
                val tex = ArticleText.wholeFormula(line)
                when {
                    !SparkText.hasVisibleText(line) -> flush()
                    line.startsWith("```") || line.startsWith("~~~") -> {
                        flush()
                        fence = Open(line.take(3), mutableListOf(), number)
                    }
                    line.startsWith("$$") && "$$" !in line.drop(2) || line == "\\[" -> {
                        flush()
                        formula = Open(if (line == "\\[") "\\]" else "$$", mutableListOf(line), number)
                    }
                    tex != null -> {
                        flush()
                        add(Kind.Formula(tex), number)
                    }
                    else -> read(line, shown.takeWhile { it == ' ' || it == '\t' }.sumOf { (if (it == '\t') 4 else 1) as Int })
                }
            }
            // An unclosed block still shows its text.
            listOfNotNull(fence, formula).forEach { add(Kind.Code(it.lines.joinToString("\n")), it.at) }
            flush()
            return blocks
        }

        private fun read(line: String, indent: Int) {
            if (line.startsWith("|")) {
                if (table.isEmpty()) { flush(); start = number }
                table += line
                return
            }
            if (table.isNotEmpty()) flush()
            if (line.startsWith(">")) {
                val first = quote.isEmpty()
                if (first) { flush(); start = number }
                val text = line.drop(1).removePrefix(" ")
                // An Obsidian callout keeps its title and loses the type.
                val callout = if (first) CALLOUT.matchEntire(text) else null
                if (callout == null) quote += text
                else if (callout.groupValues[1].isNotEmpty()) quote += listOf("**${callout.groupValues[1]}**", "")
                return
            }
            if (quote.isNotEmpty()) flush()
            if (line.matches(RULE)) {
                flush()
                return add(Kind.Rule, number)
            }
            HEADING.matchEntire(line)?.let {
                flush()
                return add(Kind.Heading(it.groupValues[1].length, it.groupValues[2]), number)
            }
            image(line)?.let {
                flush()
                return add(it, number)
            }
            FOOTNOTE.matchEntire(line)?.let {
                flush()
                start = number
                note = Kind.Footnote(it.groupValues[1], it.groupValues[2])
                return
            }
            val bullet = BULLET.matchEntire(line)
            val ordered = ORDERED.matchEntire(line)
            if (bullet != null || ordered != null) {
                flush()
                while (indents.isNotEmpty() && indents.last() > indent) indents.removeAt(indents.lastIndex)
                if (indents.lastOrNull() != indent) indents += indent
                var text = bullet?.groupValues?.get(1) ?: ordered!!.groupValues[2]
                var sign = ordered?.groupValues?.get(1) ?: "•"
                if (bullet != null) CHECKBOX.matchEntire(text)?.let {
                    sign = if (it.groupValues[1] == " ") "☐" else "☑"
                    text = it.groupValues[2]
                }
                start = number
                item = Kind.Item(text, sign, minOf(indents.size - 1, 3))
                return
            }
            if (item != null && indent >= 2 || note != null) {
                more += line
                return
            }
            if (item != null) flush()
            indents.clear()
            if (paragraph.isEmpty()) start = number
            paragraph += line
        }

        private fun uncommented(raw: String): String {
            if (!comment && "<!--" !in raw) return raw
            val kept = StringBuilder()
            var at = 0
            while (at < raw.length) {
                val next = raw.indexOf(if (comment) "-->" else "<!--", at)
                if (!comment) kept.append(raw, at, if (next < 0) raw.length else next)
                if (next < 0) break
                at = next + if (comment) 3 else 4
                comment = !comment
            }
            return kept.toString()
        }

        private fun image(line: String): Kind.Image? {
            WIKI_IMAGE.matchEntire(line)?.let {
                // The part after the bar is a width in Obsidian unless it is a word.
                val alt = it.groupValues[2]
                return Kind.Image(if (alt.all { sign -> sign.isDigit() || sign == 'x' }) "" else alt, it.groupValues[1].trimSpaces())
            }
            return IMAGE.matchEntire(line)?.let {
                Kind.Image(it.groupValues[1], it.groupValues[2].ifEmpty { it.groupValues[3] })
            }
        }

        private fun cells(line: String): List<String> {
            var text = line.removePrefix("|")
            if (text.endsWith("|") && !text.endsWith("\\|")) text = text.dropLast(1)
            val cells = mutableListOf<String>()
            val cell = StringBuilder()
            var links = 0
            var index = 0
            while (index < text.length) {
                val pair = text.substring(index, minOf(index + 2, text.length))
                if (pair == "\\|") {
                    cell.append('|')
                    index += 2
                    continue
                }
                if (pair == "[[") links += 1
                if (pair == "]]" && links > 0) links -= 1
                if (text[index] == '|' && links == 0) {
                    cells += cell.toString().trimSpaces()
                    cell.clear()
                } else {
                    cell.append(text[index])
                }
                index += 1
            }
            return cells + cell.toString().trimSpaces()
        }

        private companion object {
            // Android runs these on ICU, so every bracket is escaped, also where Java would not ask for it.
            val TABLE_CELL = Regex(""":?-+:?""")
            val CALLOUT = Regex("""\[![A-Za-z-]+\][+-]?\s*(.*)""")
            val RULE = Regex("""-{3,}|\*{3,}|_{3,}""")
            val HEADING = Regex("""(#{1,6}) +(.*)""")
            val BULLET = Regex("""[-*+] +(.*)""")
            val ORDERED = Regex("""([0-9]{1,4}[.)]) +(.*)""")
            val CHECKBOX = Regex("""\[([ xX])\] +(.*)""")
            val FOOTNOTE = Regex("""\[\^([^\]\s]+)\]:\s*(.*)""")
            val WIKI_IMAGE = Regex("""!\[\[([^\]|]+)(?:\|([^\]]*))?\]\]""")
            val IMAGE = Regex("""!\[([^\]]*)\]\((?:<([^>]+)>|([^)\s]+))(?:\s+"[^"]*")?\)""")
        }
    }
}

/** Spaces and tabs, as in the Swift parser. Other invisible signs count as text at this point. */
internal fun String.trimSpaces() = trim { it == '\t' || Character.getType(it) == Character.SPACE_SEPARATOR.toInt() }
