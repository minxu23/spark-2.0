package dev.sparkcloud.spark2.core

import java.time.LocalDate

/**
 * The list of where a saved article came from and when, which may stand at its start. Those lines join the one line below
 * its title. They are only hidden, because marks and saved places count the characters. The rules of `OriginLines.swift`.
 */
data class OriginLines(val source: String?, val published: String?, val collected: String?, /** The blocks that stand in that line now. */ val hidden: Set<Int>) {
    companion object {
        private val LINE = Regex("""(来源|发布时间|发表时间|收录时间)\s*[：:]\s*(\S.*?)\s*""")
        private val DAY = Regex("""(\d{4})(?:年|-|/)(\d{1,2})(?:月|-|/)(\d{1,2})""")

        /** Null without such a list, or with neither day in it. [kept] are blocks that must stay, such as marked ones. */
        fun of(blocks: List<ArticleBlock>, kept: Set<Int> = emptySet(), year: Int = LocalDate.now().year): OriginLines? {
            val start = (0 until minOf(4, blocks.size)).firstOrNull { blocks[it].kind is ArticleBlock.Kind.Item } ?: return null
            var source: String? = null
            var published: String? = null
            var collected: String? = null
            val hidden = mutableSetOf<Int>()
            for (index in start until blocks.size) {
                val item = blocks[index].kind as? ArticleBlock.Kind.Item ?: break
                if (item.depth != 0) break
                val text = item.text
                // A link stays in the list, where it can be pressed.
                if (index in kept || "](" in text || "://" in text || "![" in text) continue
                val found = LINE.matchEntire(ArticleText.plain(text)) ?: continue
                val (name, value) = found.destructured
                if (name == "来源") source = value else {
                    val day = DAY.matchAt(value, 0) ?: continue
                    val (y, month, date) = day.destructured
                    val words = (if (y.toInt() == year) "" else "${y.toInt()}年") + "${month.toInt()}月${date.toInt()}日"
                    if (name == "收录时间") collected = words + "收录" else published = words + "发布"
                }
                hidden += index
            }
            return if (published == null && collected == null) null else OriginLines(source, published, collected, hidden)
        }
    }
}
