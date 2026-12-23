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
    enum class Style { BOLD, ITALIC, STRIKE, CODE, HIGHLIGHT, LINK }

    data class Span(val style: Style, val start: Int, val end: Int, val address: String? = null)

    companion object {
        private val parser = Parser.builder().enabledBlockTypes(emptySet())
            .extensions(listOf(StrikethroughExtension.create(), AutolinkExtension.create())).build()

        // Private signs that stand for bold and highlight until the text is read. They cannot come from an article.
        private const val BOLD = '\uE000'
        private const val BOLD_END = '\uE001'
        private const val HIGHLIGHT = '\uE002'
        private const val HIGHLIGHT_END = '\uE003'

        private val CODE = Regex("(`+)[^`]+?\\1")
        private val WIKI_IMAGE = Regex("""!\[\[([^\]|]+)(?:\|[^\]]*)?\]\]""")
        private val NAMED_LINK = Regex("""\[\[([^\]|]+)\|([^\]]+)\]\]""")
        private val WIKI_LINK = Regex("""\[\[([^\]]+)\]\]""")
        private val BREAK = Regex("""<br\s*/?>""")
        private val STRONG = Regex("""\*\*(\S|\S.*?\S)\*\*""")
        private val MARKED = Regex("""==(\S|\S.*?\S)==""")
        // CommonMark would take such a line for the target of a link and show nothing.
        private val DEFINITION = Regex("""^( {0,3}\[[^\]]+\]):""", RegexOption.MULTILINE)

        private fun Regex.replaceIn(text: String, change: (List<String>) -> String) = replace(text) { change(it.groupValues) }

        private fun prepared(source: String): String {
            val clean = source.filter { it !in BOLD..HIGHLIGHT_END }
            val result = StringBuilder()
            var cursor = 0
            fun change(text: String): String {
                var changed = WIKI_IMAGE.replaceIn(text) { "［图片：${it[1]}］" }
                changed = NAMED_LINK.replaceIn(changed) { it[2] }
                changed = WIKI_LINK.replaceIn(changed) { it[1] }
                changed = BREAK.replaceIn(changed) { "\n" }
                // CommonMark refuses emphasis next to Chinese quotation marks, so bold is applied here.
                changed = STRONG.replaceIn(changed) { "$BOLD${it[1]}$BOLD_END" }
                changed = MARKED.replaceIn(changed) { "$HIGHLIGHT${it[1]}$HIGHLIGHT_END" }
                return DEFINITION.replaceIn(changed) { it[1] + "\\:" }
            }
            for (code in CODE.findAll(clean)) {
                result.append(change(clean.substring(cursor, code.range.first))).append(code.value)
                cursor = code.range.last + 1
            }
            return result.append(change(clean.substring(cursor))).toString()
        }

        /** The styles inside one block. Only web addresses stay links. */
        fun inline(source: String): ArticleText {
            val text = StringBuilder()
            val spans = mutableListOf<Span>()
            fun children(node: Node, visit: (Node) -> Unit) = generateSequence(node.firstChild) { it.next }.forEach(visit)
            fun visit(node: Node) {
                val start = text.length
                when (node) {
                    is Text -> text.append(node.literal)
                    is Code -> text.append(node.literal)
                    is HtmlInline -> text.append(node.literal)
                    is SoftLineBreak, is HardLineBreak -> text.append('\n')
                    is Paragraph -> if (start > 0) text.append("\n\n")
                    else -> Unit
                }
                children(node, ::visit)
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
            visit(parser.parse(prepared(source)))
            return withoutSigns(text, spans)
        }

        private fun withoutSigns(text: CharSequence, spans: List<Span>): ArticleText {
            val kept = StringBuilder()
            val places = IntArray(text.length + 1)
            val found = mutableListOf<Span>()
            val open = mutableMapOf<Style, Int>()
            for ((index, sign) in text.withIndex()) {
                places[index] = kept.length
                when (sign) {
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
