package dev.sparkcloud.spark2.core

/**
 * What the reader shows below each other: a row of its own, or texts that share one view, so that a selection can go
 * over several of them. The rules are those of `ReadingRow.swift`.
 */
class ReadingRow internal constructor(
    /** The numbers of [ReaderPage.State.lines] that it shows. */
    val lines: List<Int>,
    /** The texts in one view. Null for a row that is shown by its block. */
    val pieces: List<Piece>? = null,
) {
    sealed interface Style {
        data object Body : Style
        data object Quote : Style
        data class Item(val marker: String, val depth: Int) : Style
    }

    /** [path] is the one that highlights use. */
    data class Piece(val line: Int, val block: Int, val path: List<Int>, val text: String, val style: Style)

    companion object {
        /** All of an article in one view would make a long one slow. */
        internal const val MOST_BLOCKS = 40
        internal const val MOST_LETTERS = 8000

        /**
         * [start] begins a row of its own, because the reader can only go to the beginning of one.
         * [body] gives what stands for a block instead of itself, such as a translation alone.
         */
        internal fun rows(lines: List<ReaderPage.Row>, blocks: List<ArticleBlock>, start: Int?, isApart: Boolean = false,
                          shows: (Int) -> Boolean = { true }, body: (Int) -> List<ArticleBlock>? = { null }): List<ReadingRow> {
            val rows = mutableListOf<ReadingRow>()
            var run = mutableListOf<Piece>()
            var held = mutableListOf<Int>()
            var size = 0
            fun close() {
                // One alone needs no view for several, and a very long quote gets a view for each of its paragraphs.
                if (held.size == 1 && (run.size == 1 || size > MOST_LETTERS || run.size > 2 * MOST_BLOCKS)) rows += ReadingRow(held) else if (held.isNotEmpty()) rows += ReadingRow(held, run)
                run = mutableListOf()
                held = mutableListOf()
                size = 0
            }
            for ((index, line) in lines.withIndex()) {
                if (!shows(line.block)) continue
                val pieces = if (isApart || line.part != null) null else pieces(index, line.block, blocks[line.block], body(line.block))
                if (pieces == null) {
                    close()
                    rows += ReadingRow(listOf(index))
                    continue
                }
                val more = pieces.sumOf { it.text.length }
                if (index == start || held.size == MOST_BLOCKS || size + more > MOST_LETTERS || run.size + pieces.size > 2 * MOST_BLOCKS) close()
                run += pieces
                held += index
                size += more
            }
            close()
            return rows
        }

        /** Whether a selection can go on from this block to the next one. */
        internal fun isText(block: ArticleBlock) = pieces(0, 0, block, null) != null

        /** Null for what is no plain text: a heading, a picture, a table, a formula, or a quote that holds one. */
        private fun pieces(line: Int, block: Int, shown: ArticleBlock, body: List<ArticleBlock>?): List<Piece>? {
            fun piece(inner: ArticleBlock, path: List<Int>, isQuote: Boolean): Piece? = when (val kind = inner.kind) {
                is ArticleBlock.Kind.Paragraph -> if (ArticleText.wholeFormula(kind.text) != null) null else Piece(line, block, path, kind.text, if (isQuote) Style.Quote else Style.Body)
                is ArticleBlock.Kind.Item -> if (isQuote) null else Piece(line, block, path, kind.text, Style.Item(kind.marker, kind.depth))
                else -> null
            }
            fun all(inner: List<ArticleBlock>, isQuote: Boolean) =
                inner.mapIndexedNotNull { index, one -> piece(one, listOf(block, index), isQuote) }.takeIf { it.size == inner.size && it.isNotEmpty() }
            if (body != null) return all(body, isQuote = false)
            return (shown.kind as? ArticleBlock.Kind.Quote)?.let { all(it.blocks, isQuote = true) } ?: piece(shown, listOf(block), false)?.let(::listOf)
        }
    }
}
