package dev.sparkcloud.spark2.core

/**
 * The summary in front of an article. It stands in a draft of its own, or in the text between the facts and what it sums up.
 * The reader folds it, and shows the text below it.
 */
class Digest private constructor(val section: ReadingSection, internal val blocks: IntRange, /** The one sentence at its beginning. */ val sentence: String?, /** What follows as plain words, for the folded summary. */ val rest: String,
                                 /** About how many lines stand in it that [rest] leaves out, such as headings and tables. */ val left: Int) {
    companion object {
        /** Those that a model wrote, and what stands above the text itself after one of them. */
        private val NAMES = listOf("小结", "导读", "摘要")
        private val TEXTS = listOf("整理稿", "原文", "节目简介")
        private const val PREVIEW = 1200

        private val ArticleBlock.words get() = when (val kind = kind) {
            is ArticleBlock.Kind.Paragraph -> kind.text
            is ArticleBlock.Kind.Item -> kind.text
            else -> null
        }
        private fun ArticleBlock.names(all: List<String>) = (kind as? ArticleBlock.Kind.Heading)?.let { it.level == 2 && it.text.trim() in all } == true
        private fun ArticleBlock.isSignature() = (kind as? ArticleBlock.Kind.Paragraph)?.text?.trim()?.let { it.hasModelCredit() && it.endsWith("写成，可能有误。*") } == true
        private fun ArticleBlock.says(facts: ArticleFacts, original: String?) = (kind as? ArticleBlock.Kind.Paragraph)?.text?.lines()?.all { ArticleFacts.isKnown(it, facts, original) } == true

        /** Null where nothing would be left to read below it. */
        internal fun of(blocks: Map<ReadingSection, List<ArticleBlock>>): Digest? {
            val body = blocks[ReadingSection.BODY].orEmpty()
            val summary = blocks[ReadingSection.SUMMARY].orEmpty()
            if (body.isEmpty()) return null
            if (summary.isNotEmpty()) return make(ReadingSection.SUMMARY, summary, if (summary[0].names(NAMES)) 1..summary.lastIndex else summary.indices)
            val start = body.indexOfFirst { it.names(NAMES) || it.names(TEXTS) }.takeIf { it >= 0 && body[it].names(NAMES) } ?: return null
            // Without one of these nobody can tell where a summary ends, and it may be a chapter of the author.
            val end = (start + 1..body.lastIndex).firstOrNull { body[it].names(TEXTS) } ?: return null
            return if (end == body.lastIndex) null else make(ReadingSection.BODY, body, start + 1 until end)
        }

        private fun make(section: ReadingSection, all: List<ArticleBlock>, range: IntRange): Digest? {
            val blocks = if (!range.isEmpty() && all[range.last].isSignature()) range.first until range.last else range
            if (blocks.isEmpty()) return null
            val sentence = all[blocks.first].words?.trim()?.takeIf { it.length > 4 && it.startsWith("**") && it.endsWith("**") && "**" !in it.substring(2, it.length - 2) }?.let(ArticleText::plain)
            val rest = StringBuilder()
            var left = 0
            for (index in blocks) {
                if (rest.length > PREVIEW) break
                if (index == blocks.first && sentence != null) continue
                val words = all[index].words?.takeIf { !it.startsWith("嘉宾：") && !it.startsWith("话题：") }
                if (words == null) {
                    left += if (all[index].kind is ArticleBlock.Kind.Heading || all[index].words != null) 1 else 6
                    continue
                }
                if (rest.isNotEmpty()) rest.append('\n')
                rest.append(ArticleText.plain(words))
            }
            return Digest(section, blocks, sentence, rest.toString().firstPoints(PREVIEW), left)
        }

        /**
         * What the page says elsewhere already: the facts on the article, which stand above its title, the names of the parts,
         * and who wrote the summary. The text itself keeps all of it.
         */
        internal fun said(blocks: List<ArticleBlock>, digest: Digest?, facts: ArticleFacts, original: String?): Set<Int> {
            val said = mutableSetOf<Int>()
            for (index in blocks.indices) if (index < 3 || index == blocks.lastIndex) if (blocks[index].says(facts, original)) said += index
            if (digest?.section == ReadingSection.BODY) {
                said += digest.blocks.first - 1
                val end = (digest.blocks.last + 1..blocks.lastIndex).first { blocks[it].names(TEXTS) }
                said += digest.blocks.last + 1..end
            } else if (digest != null && blocks.firstOrNull()?.names(TEXTS) == true) said += 0
            // An article of facts alone would be an empty page.
            return if (said.size + (digest?.takeIf { it.section == ReadingSection.BODY }?.blocks?.count() ?: 0) >= blocks.size) emptySet() else said
        }
    }
}

internal fun String.hasModelCredit() = startsWith("*由 ") || startsWith("*由") && getOrNull(2)?.isDigit() == true
