package dev.sparkcloud.spark2.core

/** A meeting, a programme or one article on the page 「云端」. A service brings dozens of talks at once, and they stand there as one row. As `Cloud.swift`. */
class CloudBatch(
    val sort: Sort,
    /** Of the meeting or the programme. Empty for a single article. */
    val name: String,
    /** The newest first. */
    val items: List<ShelfItem>,
    /** How many of them are talks or episodes, and no summary or other page about the meeting or the programme. */
    val issues: Int,
    /** The first tracks of a meeting, or the title of the newest episode or talk. */
    val about: String,
    /** Whether it came or changed since the last visit. */
    val isNew: Boolean,
    /** Unix seconds: when the service changed one of them last. */
    val updated: Long,
) {
    /** How the page can be narrowed. */
    enum class Sort(val title: String) { MEETING("会议"), SHOW("播客"), ARTICLE("文章") }

    val isSingle get() = name.isEmpty()
    val id get() = (if (isNew) "new " else "") + if (isSingle) items[0].key.name else "$sort $name"
}

/** Everything of the person on the service, in rows. The latest first: those since the last visit, and the rest. */
class CloudShelf(val new: List<CloudBatch>, val earlier: List<CloudBatch>) {
    fun rows(sort: CloudBatch.Sort?): Pair<List<CloudBatch>, List<CloudBatch>> =
        if (sort == null) new to earlier else new.filter { it.sort == sort } to earlier.filter { it.sort == sort }

    /** How many articles there are, of those that are new where any is. */
    fun count(sort: CloudBatch.Sort?) = new.ifEmpty { earlier }.sumOf { if (sort == null || it.sort == sort) it.issues else 0 }

    internal class Piece(val item: ShelfItem, val updated: Long, val isNew: Boolean, val track: String? = null, val isAbout: Boolean = false)

    internal companion object {
        fun of(pieces: List<Piece>): CloudShelf {
            val groups = LinkedHashMap<Triple<CloudBatch.Sort, String, Boolean>, MutableList<Piece>>()
            val singles = mutableListOf<CloudBatch>()
            for (piece in pieces.sortedWith(compareByDescending<Piece> { it.updated }.thenBy { it.item.id })) {
                val sort = when (piece.item.category) { "会议" -> CloudBatch.Sort.MEETING; "播客" -> CloudBatch.Sort.SHOW; else -> CloudBatch.Sort.ARTICLE }
                val name = if (sort == CloudBatch.Sort.ARTICLE) "" else piece.item.source.orEmpty()
                if (name.isEmpty()) singles += CloudBatch(sort, "", listOf(piece.item), 1, "", piece.isNew, piece.updated)
                else groups.getOrPut(Triple(sort, name, piece.isNew)) { mutableListOf() } += piece
            }
            val batches = groups.map { (group, all) ->
                val tracks = all.mapNotNull { it.track?.ifEmpty { null } }.distinct().take(3)
                val issues = all.filter { !it.isAbout }
                CloudBatch(group.first, group.second, all.map { it.item }, issues.size,
                           if (tracks.isEmpty()) issues.firstOrNull()?.item?.title.orEmpty() else tracks.joinToString("、"), group.third, all[0].updated)
            }
            val (new, earlier) = (batches + singles).sortedWith(compareByDescending<CloudBatch> { it.updated }.thenByDescending { it.id }).partition { it.isNew }
            return CloudShelf(new, earlier)
        }
    }
}
