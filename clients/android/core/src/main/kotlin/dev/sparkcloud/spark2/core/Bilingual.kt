package dev.sparkcloud.spark2.core

/**
 * An article in which translations stand below their paragraphs as quotes. Nothing is translated here,
 * the person only chooses which of the two is on the screen. The rules are those of `Bilingual.swift`.
 */
class Bilingual private constructor(
    /** The blocks of the translations by those of their originals, and the other way round. */
    private val translations: Map<Int, Int>, private val originals: Map<Int, Int>, private val blocks: List<ArticleBlock>,
) {
    enum class Language(val title: String) { BOTH("对照"), CHINESE("中文"), ORIGINAL("原文") }

    fun shows(block: Int, language: Language) = when (language) {
        Language.BOTH -> true
        Language.CHINESE -> block !in translations
        Language.ORIGINAL -> block !in originals
    }

    /** The block to go to when this one is not on the screen. */
    fun visible(block: Int, language: Language) = if (shows(block, language)) block else translations[block] ?: originals[block] ?: block

    /** What stands in the quote of a translation, in the form of its original. Null for everything else, and where the original is a quote itself. */
    fun body(block: Int): List<ArticleBlock>? {
        val original = blocks[originals[block] ?: return null].kind
        val inner = (blocks[block].kind as? ArticleBlock.Kind.Quote)?.blocks ?: return null
        if (original is ArticleBlock.Kind.Quote) return null
        val text = (inner.singleOrNull()?.kind as? ArticleBlock.Kind.Paragraph)?.text ?: return inner
        return listOf(inner[0].copy(kind = when (original) {
            is ArticleBlock.Kind.Heading -> original.copy(text = text)
            is ArticleBlock.Kind.Item -> original.copy(text = text)
            else -> inner[0].kind
        }))
    }

    companion object {
        /** Null for an article that merely quotes something here and there. */
        fun of(blocks: List<ArticleBlock>): Bilingual? {
            val pairs = mutableMapOf<Int, Int>()
            val originals = mutableMapOf<Int, Int>()
            var paragraphs = 0
            var translated = 0
            // What a model wrote stands above, and the facts on the article above that.
            val start = blocks.indexOfLast { block -> (block.kind as? ArticleBlock.Kind.Heading)?.let { it.level == 2 && it.text in listOf("原文", "整理稿") } == true }
            for ((index, block) in blocks.withIndex()) {
                // A translation has none of its own.
                if (index in originals) continue
                val words = text(block) ?: continue
                val next = blocks.getOrNull(index + 1)
                val inner = (next?.kind as? ArticleBlock.Kind.Quote)?.blocks
                val translation = if (inner == null || !isForeign(words)) null else text(next)
                if (translation != null && isTranslation(translation, words)) {
                    pairs[index] = index + 1
                    originals[index + 1] = index
                    // Several items of a list may have their translations in one quote.
                    val items = inner!!.count { it.kind is ArticleBlock.Kind.Item }
                    if (block.kind is ArticleBlock.Kind.Item) for (earlier in (index - 1 downTo 0).take(maxOf(0, items - 1))) {
                        val item = blocks[earlier].kind as? ArticleBlock.Kind.Item ?: break
                        if (earlier in pairs || !isForeign(item.text)) break
                        pairs[earlier] = index + 1
                    }
                }
                val paragraph = (block.kind as? ArticleBlock.Kind.Paragraph)?.text
                if (index >= start && paragraph != null && !ArticleFacts.isFact(paragraph) && !paragraph.startsWith("*由 ")) {
                    paragraphs += 1
                    if (index in pairs) translated += 1
                }
            }
            // A short piece of news has only one or two paragraphs, and then every one of them must have its translation.
            val fits = pairs.size >= 3 && pairs.size * 10 >= paragraphs * 3 || paragraphs > 0 && translated == paragraphs
            return if (fits) Bilingual(pairs, originals, blocks) else null
        }

        private fun text(block: ArticleBlock): String? = when (val kind = block.kind) {
            is ArticleBlock.Kind.Paragraph -> kind.text
            is ArticleBlock.Kind.Heading -> kind.text
            is ArticleBlock.Kind.Item -> kind.text
            is ArticleBlock.Kind.Quote -> kind.blocks.mapNotNull(::text).joinToString("\n")
            else -> null
        }

        private fun isHan(letter: Int) = letter in 0x4E00..0x9FFF
        private val ADDRESS = Regex("""\]\(<[^<>]{0,8000}>\)|\]\([^)\]\s]{0,8000}\)|https?://[^\s)>]+""")

        /** Addresses say nothing about the language around them. */
        private fun words(text: String) = if ("://" in text) ADDRESS.replace(text, "]") else text

        /** Mostly Chinese, or beside its Chinese only names that the original has too. */
        private fun isTranslation(text: String, original: String): Boolean {
            if (words(text).none { isHan(it.code) }) return false
            if (!isForeign(text)) return true
            fun names(text: String): Set<String> {
                val plain = words(text).lowercase()
                return plain.map { if (it.isLetter() && !isHan(it.code)) it else ' ' }.joinToString("").split(' ').filterTo(mutableSetOf()) { it.isNotEmpty() }
            }
            return names(original).containsAll(names(text))
        }

        /** Below a Chinese paragraph a quote is a quote. Japanese has its own letters beside the Chinese ones. */
        private fun isForeign(text: String): Boolean {
            val letters = words(text).points().filter(Character::isAlphabetic)
            return letters.isNotEmpty() && (letters.count(::isHan) * 5 <= letters.size || letters.any { it in 0x3040..0x30FF })
        }
    }
}
