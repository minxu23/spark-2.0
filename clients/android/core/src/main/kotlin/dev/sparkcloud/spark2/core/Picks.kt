package dev.sparkcloud.spark2.core

/** An article that 「推荐」 shows, and why. No model is asked. */
data class Pick(val item: ShelfItem, val reason: String)

/** Chooses three articles from what the person did before: marks, stars and what was read to its end. */
internal class Picks(private val all: List<Article>) {
    class Article(val id: String, val category: String, val source: String, val updated: Long, /** Has a text, and is no note of the person. */ val isReady: Boolean, val state: LocalLibrary.State,
                  /** Somebody shared it a few days ago. */ val isGift: Boolean = false)

    /** What the person did with the articles of one source or category. */
    private class Taste(articles: List<Article>) {
        val marks = articles.sumOf { it.state.notes.coerceAtMost(5) }
        val stars = articles.count { it.state.starred }
        val read = articles.count { it.state.read }
        /** Never read counts as longest ago. */
        val opened = articles.maxOf { it.state.opened ?: 0 }
        /** With few articles one more or less says little. */
        val worth = (marks + 3.0 * stars + 2.0 * read) / (articles.size + 4)
    }

    private val Article.group get() = source.ifEmpty { "/$category" }
    private val sources = all.groupBy { it.group }.mapValues { Taste(it.value) }
    private val categories = all.groupBy { it.category }.mapValues { Taste(it.value) }

    private fun worth(one: Article) = (if (one.isGift) 1.0 else 0.0) + sources.getValue(one.group).worth + categories.getValue(one.category).worth / 2

    private fun reason(one: Article) = sources.getValue(one.group).let { taste ->
        when {
            one.isGift -> "最近分享给你"
            taste.marks > 0 -> "在这个来源划过线"
            taste.stars > 0 -> "给这个来源加过星标"
            taste.read > 0 -> "常读这个来源"
            worth(one) > 0 -> "常读这个分类"
            else -> "最近更新"
        }
    }

    /** Pairs of an article and the reason. The last of three comes from what was hardly read of late, so that the choice does not narrow. */
    fun choose(): List<Pair<String, String>> {
        val open = all.filter { it.isReady && !it.state.read }.sortedWith(compareByDescending<Article> { worth(it) }.thenByDescending { it.updated }.thenBy { it.id })
        val chosen = mutableListOf<Pair<Article, String>>()
        // One of each source, as long as there are enough of them.
        for (one in open.distinctBy { it.group } + open) if (chosen.size < 2 && chosen.none { it.first.id == one.id }) chosen += one to reason(one)
        val rest = open.filter { one -> chosen.none { it.first.id == one.id } }
        val known = chosen.map { it.first.group }.toSet()
        rest.sortedWith(compareBy<Article> { it.group in known }.thenBy { sources.getValue(it.group).opened }.thenByDescending { it.updated }.thenBy { it.id }).firstOrNull()?.let {
            chosen += it to if (it.group in known) reason(it) else if (sources.getValue(it.group).opened == 0L) "还没有读过这个来源" else "最近很少读这个来源"
        }
        return chosen.map { it.first.id to it.second }
    }
}
