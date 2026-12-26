package dev.sparkcloud.spark2.core

import org.commonmark.node.AbstractVisitor
import org.commonmark.node.Code
import org.commonmark.node.Emphasis
import org.commonmark.node.HardLineBreak
import org.commonmark.node.HtmlInline
import org.commonmark.node.SoftLineBreak
import org.commonmark.node.StrongEmphasis
import org.commonmark.node.Text
import org.commonmark.parser.Parser

/** The one layout for quoted highlights and their comments, on every page that lists them. The rules of `QuoteMarkup.swift`. */
object QuoteMarkup {
    data class Block(val text: String, val isHeading: Boolean = false, /** The sign before an item of a list. */ val marker: String? = null)

    /** A stretch of the words of one block. */
    data class Run(val text: String, val isBold: Boolean = false, val isItalic: Boolean = false)

    private val SIGNS = Regex("""!\[[^\]\n]*]\((?:<[^>\n]*>|[^)\n]*)\)|\[\^[^\]\n]+]|==|<br\s*/?>""")
    private val QUOTED = Regex("""^\s*(?:>\s?)+""")
    private val HEADING = Regex("""#{1,6}\s+""")
    private val ITEM = Regex("""[-*+]\s+""")
    private val NUMBERED = Regex("""(\d{1,3}[.)])\s+""")

    /** A quote is a piece of the Markdown file. Its signs are dropped; bold text and lists stay. */
    fun blocks(source: String): List<Block> = source.lines().mapNotNull { raw ->
        var line = raw.replace(SIGNS, "").replace(QUOTED, "").trim()
        var isHeading = false
        var marker: String? = null
        HEADING.matchAt(line, 0)?.let { isHeading = true; line = line.substring(it.value.length) }
            ?: ITEM.matchAt(line, 0)?.let { marker = "•"; line = line.substring(it.value.length) }
            ?: NUMBERED.matchAt(line, 0)?.let { marker = it.groupValues[1]; line = line.substring(it.value.length) }
        if (line.isEmpty()) null else Block(line, isHeading, marker)
    }

    /**
     * What was marked on a phone is the words as they were shown, and a star or a sign in them is one of theirs.
     * Only a quote that shows signs a reader would not see on the screen is read as Markdown.
     */
    fun isMarked(source: String) = MARKED.containsMatchIn(source)
    private val MARKED = Regex("""\*\*\S|]\(https?:|\[\^[^\]\s]+]|(?:^|\n)\s*(?:#{2,6}|>|[-*+])[ \t]""")

    /** The lines as they are. */
    fun literal(source: String): List<Block> = source.lines().mapNotNull { line -> line.trim().takeIf { it.isNotEmpty() }?.let { Block(it) } }

    /** Bold and italic are kept. A link is read as its words. */
    fun runs(text: String): List<Run> {
        val runs = mutableListOf<Run>()
        var bold = 0
        var italic = 0
        fun add(words: String) {
            val last = runs.lastOrNull()
            if (last != null && last.isBold == bold > 0 && last.isItalic == italic > 0) runs[runs.lastIndex] = last.copy(text = last.text + words)
            else runs += Run(words, bold > 0, italic > 0)
        }
        // A word in front keeps a line that begins with a number or a sign from being taken for a list.
        parser.parse("x $text").accept(object : AbstractVisitor() {
            override fun visit(node: Text) = add(node.literal)
            override fun visit(node: Code) = add(node.literal)
            // What looks like a tag may be a word of the article.
            override fun visit(node: HtmlInline) = add(node.literal)
            override fun visit(node: SoftLineBreak) = add(" ")
            override fun visit(node: HardLineBreak) = add(" ")
            override fun visit(node: StrongEmphasis) { bold += 1; visitChildren(node); bold -= 1 }
            override fun visit(node: Emphasis) { italic += 1; visitChildren(node); italic -= 1 }
        })
        runs.firstOrNull()?.let { runs[0] = it.copy(text = it.text.removePrefix("x ")) }
        return runs.filter { it.text.isNotEmpty() }
    }

    private val parser = Parser.builder().build()

    /** What a quote says, as one line. */
    fun plain(source: String): String =
        if (isMarked(source)) blocks(source).joinToString(" ") { block -> runs(block.text).joinToString("") { it.text } } else literal(source).joinToString(" ") { it.text }

    /** What a long quote shows while it is folded, and whether anything was left out. */
    fun folded(blocks: List<Block>, characters: Int = 240, count: Int = 6): Pair<List<Block>, Boolean> {
        val shown = mutableListOf<Block>()
        var room = characters
        for (block in blocks) {
            if (shown.size >= count || room <= 0) return shown to true
            // A little over the limit is shown whole, so that 「展开」 never reveals only a few words.
            if (block.text.length <= room + 60) {
                shown += block
                room -= block.text.length
            } else {
                var end = block.text.take(if (block.text[room - 1].isHighSurrogate()) room - 1 else room)
                // Half of a pair of stars would be shown as stars.
                if (end.split("**").size % 2 == 0) end += "**"
                shown += block.copy(text = "$end…")
                return shown to true
            }
        }
        return shown to false
    }
}
