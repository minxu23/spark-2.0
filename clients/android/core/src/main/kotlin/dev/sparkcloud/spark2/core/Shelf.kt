package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** What a list keeps to. The names are those of `contracts/api/书架列表与简报.md`. */
data class ShelfFilter(val category: String = "", val source: String = "", val list: Collected = Collected.ALL, /** Only the articles that belong to the person. */ val isMine: Boolean = false, /** The articles with this tag, in the library of this phone. */ val tag: String = "", /** The articles of a folded group, in the library of this phone. */ val fold: FoldRule? = null, val paperFormat: PaperFormat? = null, val year: Int? = null,
    val month: Int? = null, val opened: Boolean? = null) {
    enum class PaperFormat { PDF, TEXT }
    enum class Collected(val key: String) { ALL(""), STARRED("starred"), LATER("later"), UNREAD("unread"), NOTES("notes"), /** What others shared. Only the lists of this phone know it. */ SHARED("shared"), /** Those of [NOTES] with words of the person. Only this phone knows them. */ REMARKED("remarked"), /** Everything of the person on the service. Only the lists of this phone know it. */ CLOUD("cloud") }

    /** Only what is chosen, because an older service would ignore a filter and send everything. */
    internal val payload: Map<String, String>
        get() = mapOf("year" to year?.toString().orEmpty(), "month" to month?.toString().orEmpty(), "opened" to opened?.toString().orEmpty(), "paperFormat" to paperFormat?.name.orEmpty(), "category" to category, "source" to source, "list" to list.key, "owned" to if (isMine) "mine" else "", "tag" to tag, "fold" to fold?.let { json.encodeToString(it.where) }.orEmpty()).filterValues { it.isNotEmpty() }

    val title: String
        get() = when (list) {
            Collected.STARRED -> "星标"
            Collected.LATER -> "稍后再读"
            Collected.UNREAD -> "未读"
            Collected.NOTES, Collected.REMARKED -> "读书笔记"
            Collected.SHARED -> "与我分享"
            Collected.CLOUD -> "云端"
            Collected.ALL -> if (fold != null) fold.name else if (tag.isNotEmpty()) tag else source.ifEmpty { if (category == UNCATEGORIZED) "未分类" else category.ifEmpty { "全部资料" } }
        }

    companion object {
        /** The name that the service uses for materials without a category. */
        const val UNCATEGORIZED = "none"
        /** The parts of the shelf, in the order of Spark 1.0. */
        val CATEGORIES = listOf("随手记", "剪藏", "论文", "会议", "播客", "信息", "报告")
    }
}

@Serializable
data class ShelfFacets(val total: Int, val mine: Int = total, val categories: List<Count> = emptyList(), val sources: List<Count> = emptyList(),
                       val lists: Lists? = null, /** The folded groups of this phone, by the identifiers of their rules. */ val groups: List<Count> = emptyList()) {
    @Serializable
    data class Count(val name: String, val count: Int, /** Only the library of this phone knows it. */ val unread: Int? = null)

    @Serializable
    data class Lists(val starred: Int, val later: Int, val unread: Int, val notes: Int, /** What others shared. */ val shared: Int = 0)
}

@Serializable
data class DailyBrief(val today: Long, val total: Int, val unread: Int, val items: List<ShelfItem>, val edition: ShelfItem? = null)
