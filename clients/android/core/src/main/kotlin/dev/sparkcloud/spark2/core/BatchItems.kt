package dev.sparkcloud.spark2.core

internal val batchCharacters = Regex("\\X")

private val watch = "https://${FeedSource.YOUTUBE.first { it.startsWith("www.") }}/watch?v="

data class BatchItems(val items: List<BatchTask.Item>, val unable: Int)

private fun FeedItem.batchItem(owner: Feed): BatchTask.Item {
    val sound = video.isEmpty() && audio.isNotEmpty()
    val list = owner.feed ?: owner.address
    val page = when {
        video.isNotEmpty() -> watch + video
        sound && (link.isEmpty() || PrivateAddress.forBatch(link)) -> list
        else -> link
    }
    val name = if (title.length <= 300) title else batchCharacters.findAll(title).take(300).joinToString("") { it.value }
    return BatchTask.Item(page, name, owner.kind, owner.title, published, video.ifEmpty { null },
        if (sound) BatchTask.Item.mark(audio) else null, list.takeIf { sound })
}

fun Subscriptions.batchItems(entries: List<Subscriptions.Entry>, id: String): BatchItems {
    val owner = state.value.feeds.firstOrNull { it.id == id } ?: return BatchItems(emptyList(), entries.size)
    val items = entries.map { it.item.batchItem(owner) }.filter { it.isValid }
    return BatchItems(items, entries.size - items.size)
}

fun Subscriptions.batchItems(candidates: List<Subscriptions.Candidate>): BatchItems {
    val feeds = state.value.feeds.associateBy { it.id }
    val items = candidates.mapNotNull { candidate -> feeds[candidate.source]?.let { candidate.entry.batchItem(it) } }.filter { it.isValid }
    return BatchItems(items, candidates.size - items.size)
}

internal fun LocalLibrary.Entry.batchItem(feeds: List<Feed>): BatchTask.Item {
    val movie = video ?: link?.let(WebAddress::video)
    val owner = feeds.firstOrNull { it.id == feed }
    val list = if (movie == null && audio != null && owner != null) owner.feed ?: owner.address else null
    val page = when {
        movie != null -> watch + movie
        list != null && (link.isNullOrEmpty() || PrivateAddress.forBatch(link)) -> list
        else -> link.orEmpty()
    }
    return BatchTask.Item(page, title, category.takeIf { it in BatchTask.kinds } ?: "剪藏", source, published, movie,
        if (list != null) audio?.let { BatchTask.Item.mark(it) } else null, list)
}

suspend fun MobileSession.batchItems(ids: List<String>): BatchItems {
    val feeds = subscriptions?.state?.value?.feeds.orEmpty()
    val items = ids.mapNotNull { id ->
        val entry = try { library?.entry(id) } catch (_: LocalLibrary.Problem) { null }
        entry?.takeUnless { it.archived }?.batchItem(feeds)?.takeIf { it.isValid }
    }
    return BatchItems(items, ids.size - items.size)
}
