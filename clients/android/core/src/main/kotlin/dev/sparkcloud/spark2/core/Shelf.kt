package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable

/** What a list keeps to. The names are those of `contracts/api/书架列表与简报.md`. */
data class ShelfFilter(val category: String = "", val source: String = "", val list: Collected = Collected.ALL, /** Only the articles that belong to the person. */ val isMine: Boolean = false) {
    enum class Collected(val key: String) { ALL(""), STARRED("starred"), LATER("later"), UNREAD("unread"), NOTES("notes"), /** What others shared. Only the lists of this phone know it. */ SHARED("shared") }

    /** Only what is chosen, because an older service would ignore a filter and send everything. */
    internal val payload: Map<String, String>
        get() = mapOf("category" to category, "source" to source, "list" to list.key, "owned" to if (isMine) "mine" else "").filterValues { it.isNotEmpty() }

    val title: String
        get() = when (list) {
            Collected.STARRED -> "星标"
            Collected.LATER -> "稍后再读"
            Collected.UNREAD -> "未读"
            Collected.NOTES -> "读书笔记"
            Collected.SHARED -> "与我共享"
            Collected.ALL -> source.ifEmpty { if (category == UNCATEGORIZED) "未分类" else category.ifEmpty { "全部资料" } }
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
                       val lists: Lists? = null) {
    @Serializable
    data class Count(val name: String, val count: Int, /** Only the library of this phone knows it. */ val unread: Int? = null)

    @Serializable
    data class Lists(val starred: Int, val later: Int, val unread: Int, val notes: Int, /** What others shared. */ val shared: Int = 0)
}

@Serializable
data class DailyBrief(val today: Long, val total: Int, val unread: Int, val items: List<ShelfItem>, val edition: ShelfItem? = null)
