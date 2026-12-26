package dev.sparkcloud.spark2.core

import org.commonmark.ext.autolink.AutolinkExtension
import org.commonmark.ext.gfm.strikethrough.Strikethrough
import org.commonmark.ext.gfm.strikethrough.StrikethroughExtension
import org.commonmark.node.Code
import org.commonmark.node.Emphasis
import org.commonmark.node.HardLineBreak
import org.commonmark.node.HtmlInline
import org.commonmark.node.Link
import org.commonmark.node.Node
import org.commonmark.node.Paragraph
import org.commonmark.node.SoftLineBreak
import org.commonmark.node.StrongEmphasis
import org.commonmark.node.Text
import org.commonmark.parser.Parser

/** The text of one block without its Markdown signs, and the styles of its parts. */
data class ArticleText(val text: String, val spans: List<Span>) {
    enum class Style { BOLD, ITALIC, STRIKE, CODE, HIGHLIGHT, LINK, FORMULA, FOOTNOTE }

    /** `address` is the target of a link, the label of a footnote, or "display" for a formula that was written as one of its own. */
    data class Span(val style: Style, val start: Int, val end: Int, val address: String? = null)

    companion object {
        private val parser = Parser.builder().enabledBlockTypes(emptySet())
            .extensions(listOf(StrikethroughExtension.create(), AutolinkExtension.create())).build()

        // Private signs that stand for bold and highlight until the text is read. They cannot come from an article.
        private const val BOLD = '\uE000'
        private const val BOLD_END = '\uE001'
        private const val HIGHLIGHT = '\uE002'
        private const val HIGHLIGHT_END = '\uE003'
        private const val FORMULA = '\uE004'
        private const val FORMULA_END = '\uE005'
        private const val FOOTNOTE = '\uE006'
        private const val FOOTNOTE_END = '\uE007'
        private const val LONGEST = 20_000

        private val WIKI_IMAGE = Regex("""!\[\[([^\[\]|\n]{1,400})(?:\|[^\[\]\n]{0,400})?\]\]""")
        private val NAMED_LINK = Regex("""\[\[([^\[\]|\n]{1,400})\|([^\[\]\n]{1,400})\]\]""")
        private val WIKI_LINK = Regex("""\[\[([^\[\]\n]{1,400})\]\]""")
        private val BREAK = Regex("""<br\s*/?>""")
        private val STRONG = Regex("""\*\*(\S|\S.{0,1500}?\S)\*\*""")
        private val MARKED = Regex("""(?<!=)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)""")
        // A web address may hold `==`, as WeChat's do. The same rule as on the Web.
        private val ADDRESS = Regex("""(?<=\]\()<?(?:[^\s()<>]|\([^\s()]*\))+|https?://(?:[^\s<>\[\]()"'`\x{80}-\x{10FFFF}]|\([^\s()]*\))+""")
        private const val SIGN = '\uE010'
        private fun hideSigns(text: String) = if ("==" !in text) text else ADDRESS.replace(text) { found ->
            val closing = found.value.startsWith("http") && found.value.endsWith("==") &&
                !text.substring(0, found.range.first).endsWith("](")
            val kept = if (closing) found.value.length - 2 else found.value.length
            found.value.substring(0, kept).replace('=', SIGN) + found.value.substring(kept)
        }
        private val NOTE = Regex("""\[\^([^\]\s]{1,100})\]""")
        /** The same rules as on the Web. A dollar sign before a number that ends a pair is money. */
        private val TEX = Regex(
            """\$\$([\s\S]{1,4000}?)\$\$|\\\[([\s\S]{1,4000}?)\\\]|\\\(([^\n]{1,2000}?)\\\)|(?<![\\$\d])\$(?!\s|\$)([^$\n]+?)(?<!\s)\$(?![\d$])""",
        )
        // CommonMark would take such a line for the target of a link and show nothing.
        private val DEFINITION = Regex("""^( {0,3}\[[^\]]+\]):""", RegexOption.MULTILINE)

        private fun Regex.replaceIn(text: String, change: (List<String>) -> String) = replace(text) { change(it.groupValues) }

        /** Each one is looked up some thousand letters ahead. */
        private val OPENING = Regex("""\\[\[(]""")
        /** Clipped pages write an ordinary bracket as `\\[`, so what stands between two of them must look like TeX. */
        private fun looksLikeTeX(text: String) = text.any { it in "\\^_={}" }

        /** The TeX of a block that is one formula and nothing else. */
        fun wholeFormula(source: String): String? {
            val text = source.trim()
            val dollars = text.startsWith("$$") && text.endsWith("$$")
            val brackets = text.startsWith("\\[") && text.endsWith("\\]")
            if (text.length <= 4 || !dollars && !brackets) return null
            val tex = text.substring(2, text.length - 2).trim()
            return tex.takeIf { it.isNotEmpty() && (if (dollars) "$$" else "\\]") !in it && (dollars || looksLikeTeX(it)) }
        }

        private class Formula(val tex: String, val display: Boolean)

        private fun takeFormulas(text: String, found: MutableList<Formula>): String {
            if ('$' !in text && '\\' !in text) return text
            return TEX.replaceIn(text) { groups ->
                val group = (1..4).first { groups[it].isNotEmpty() }
                val tex = groups[group].trim()
                if (tex.isEmpty() || group in 2..3 && !looksLikeTeX(tex)) return@replaceIn groups[0]
                found += Formula(tex, group < 3)
                "$FORMULA${found.size - 1}$FORMULA_END"
            }
        }

        private fun prepared(clean: String, formulas: MutableList<Formula>): String = outsideCode(clean) { text ->
            var changed = takeFormulas(text, formulas)
            changed = WIKI_IMAGE.replaceIn(changed) { "［图片：${it[1]}］" }
            changed = NAMED_LINK.replaceIn(changed) { it[2] }
            changed = WIKI_LINK.replaceIn(changed) { it[1] }
            changed = BREAK.replaceIn(changed) { "\n" }
            // CommonMark refuses emphasis next to Chinese quotation marks, so bold is applied here.
            changed = STRONG.replaceIn(changed) { "$BOLD${it[1]}$BOLD_END" }
            changed = MARKED.replaceIn(hideSigns(changed)) { "$HIGHLIGHT${it[1]}$HIGHLIGHT_END" }.replace(SIGN, '=')
            changed = NOTE.replaceIn(changed) { "$FOOTNOTE${it[1]}$FOOTNOTE_END" }
            DEFINITION.replaceIn(changed) { it[1] + "\\:" }
        }

        /** Finds code as ``(`+)[^`]+?\1`` does, but in one pass. */
        private fun outsideCode(text: String, change: (String) -> String): String {
            val result = StringBuilder()
            var cursor = 0
            var place = 0
            var openCount = 0
            var openEnd = 0
            while (true) {
                val start = text.indexOf('`', place)
                if (start < 0) break
                var end = start
                while (end < text.length && text[end] == '`') end += 1
                var count = end - start
                if (openCount > 0) {
                    val shared = minOf(openCount, count)
                    result.append(change(text.substring(cursor, openEnd - shared))).append(text, openEnd - shared, start + shared)
                    cursor = start + shared
                    count -= shared
                }
                openCount = count
                openEnd = end
                place = end
            }
            return result.append(change(text.substring(cursor))).toString()
        }

        /** The words of a block as the screen shows them, without their styles. */
        fun plain(source: String): String = inline(source).text

        /** The styles inside one block. Only web addresses stay links. */
        fun inline(source: String): ArticleText {
            // Composed, because the ranges of highlights count these characters.
            val clean = SparkText.nfc(source.filter { it !in BOLD..FOOTNOTE_END })
            // No writer makes such a paragraph, and looking for styles in it could take minutes.
            if (clean.length > LONGEST || OPENING.findAll(clean).take(301).count() > 300) return ArticleText(clean, emptyList())
            val formulas = mutableListOf<Formula>()
            val text = StringBuilder()
            val spans = mutableListOf<Span>()
            fun enter(node: Node) {
                when (node) {
                    is Text -> text.append(node.literal)
                    is Code -> text.append(node.literal)
                    is HtmlInline -> text.append(node.literal)
                    is SoftLineBreak, is HardLineBreak -> text.append('\n')
                    is Paragraph -> if (text.isNotEmpty()) text.append("\n\n")
                    else -> Unit
                }
            }
            fun leave(node: Node, start: Int) {
                val style = when (node) {
                    is StrongEmphasis -> Style.BOLD
                    is Emphasis -> Style.ITALIC
                    is Strikethrough -> Style.STRIKE
                    is Code -> Style.CODE
                    is Link -> Style.LINK
                    else -> return
                }
                val address = (node as? Link)?.destination?.let(ArticleBlock::webAddress)
                if (text.length > start && (style != Style.LINK || address != null)) spans += Span(style, start, text.length, address)
            }
            // Without calling itself, because signs can lie inside each other thousands of times.
            // The parser itself looks for addresses by calling itself, and such a text is no writing.
            val root = try { parser.parse(prepared(clean, formulas)) } catch (_: StackOverflowError) { return ArticleText(clean, emptyList()) }
            val starts = ArrayList<Int>()
            var node: Node? = root
            while (node != null) {
                starts += text.length
                enter(node)
                var next = node.firstChild
                while (next == null && node != null) {
                    leave(node, starts.removeAt(starts.lastIndex))
                    if (node === root) node = null else { next = node.next; node = node.parent }
                }
                node = next
            }
            return withoutSigns(text, spans, formulas)
        }

        private fun withoutSigns(text: CharSequence, spans: List<Span>, formulas: List<Formula>): ArticleText {
            val kept = StringBuilder()
            val places = IntArray(text.length + 1)
            val found = mutableListOf<Span>()
            val open = mutableMapOf<Style, Int>()
            var skipTo = 0
            for ((index, sign) in text.withIndex()) {
                places[index] = kept.length
                if (index < skipTo) continue
                when (sign) {
                    FORMULA -> {
                        val end = text.indexOf(FORMULA_END, index)
                        val formula = if (end < 0) null else formulas.getOrNull(text.substring(index + 1, end).toIntOrNull() ?: -1)
                        if (formula != null) {
                            found += Span(Style.FORMULA, kept.length, kept.length + formula.tex.length, if (formula.display) "display" else null)
                            kept.append(formula.tex)
                            skipTo = end + 1
                        }
                    }
                    FORMULA_END -> Unit
                    FOOTNOTE -> open.putIfAbsent(Style.FOOTNOTE, kept.length)
                    FOOTNOTE_END -> open.remove(Style.FOOTNOTE)?.let { found += Span(Style.FOOTNOTE, it, kept.length, kept.substring(it)) }
                    BOLD -> open.putIfAbsent(Style.BOLD, kept.length)
                    HIGHLIGHT -> open.putIfAbsent(Style.HIGHLIGHT, kept.length)
                    BOLD_END -> open.remove(Style.BOLD)?.let { found += Span(Style.BOLD, it, kept.length) }
                    HIGHLIGHT_END -> open.remove(Style.HIGHLIGHT)?.let { found += Span(Style.HIGHLIGHT, it, kept.length) }
                    else -> kept.append(sign)
                }
            }
            places[text.length] = kept.length
            return ArticleText(kept.toString(), spans.map { it.copy(start = places[it.start], end = places[it.end]) } + found)
        }
    }
}
