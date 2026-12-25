package dev.sparkcloud.spark2.core

/** What went into the trash, on this phone and on the service. */
class Discarded internal constructor(internal val here: List<String>, internal val there: List<String>, val count: Int) {
    /** One of them lies on both sides. */
    val hasBoth get() = here.size + there.size > count
}

/** Whether the person may put this one into the trash. */
fun Connection.canArchive(item: ShelfItem): Boolean = item.kind == ResourceKind.DOC && when (item.away) {
    null -> isLocal
    // For another version the one of this phone goes too.
    ShelfItem.Away.OWN, ShelfItem.Away.REPORT, ShelfItem.Away.VERSION -> guests?.service?.let { !it.ended && it.info.mayWrite } == true
    ShelfItem.Away.SHARED -> false
}

/** The article of this phone that a row stands for. Null when only the service has it. */
private fun Connection.near(item: ShelfItem): String? = (listOf(item.key) + guests?.others(item.key).orEmpty()).firstOrNull { !it.isAway }?.id

/** To be asked before they go, because afterwards nobody knows which belong together. */
fun Connection.discarding(items: List<ShelfItem>): Discarded = Discarded(items.mapNotNull(::near), items.filter { it.away != null }.map { it.id }, items.size)

/** Moves articles into the trash and then reads the lists once. Returns what stayed and why. */
suspend fun Connection.archive(items: List<ShelfItem>): String? = whole {
    var left = 0
    var row = 0
    var reason: String? = null
    for (item in items) {
        // After three in a row the service is hardly there, and every other one would wait for it as long.
        val problem = if (row < 3) moveAll(item) else reason
        if (problem == null) row = 0 else { left += 1; row += 1; reason = reason ?: problem }
    }
    refreshLists()
    if (left == 0) null else if (items.size == 1) reason else "有 $left 篇没有移动。$reason"
}

private suspend fun Connection.moveAll(item: ShelfItem): String? {
    val near = near(item)
    if (item.away != null) {
        val service = guests?.service ?: return "连接已经断开。"
        if (!canArchive(item)) return "没有权限移动这篇。"
        // First there. If only the older one of this phone were gone, no list would show the other any more.
        service.move(true, item.id, item.rev)?.let { return it }
    }
    return near?.let { discard(it) }
}

private suspend fun Connection.discard(id: String): String? {
    try { (library ?: return "这里不能移到废纸篓。").setArchived(id, true) } catch (problem: LocalLibrary.Problem) { return problem.words }
    val key = ShelfItem.Key(ResourceKind.DOC, id)
    forget(key)
    pages.remove(key)
    return null
}

/** Takes them out of the trash again. Returns what went wrong. */
suspend fun Connection.putBack(items: Discarded): String? = whole {
    var problem: String? = null
    for (id in items.here) try { library?.setArchived(id, false) } catch (failure: LocalLibrary.Problem) { problem = problem ?: failure.words }
    val service = guests?.service
    for (id in items.there) {
        val failure = if (service == null || service.ended) "连接已经断开。" else try {
            val content = service.client.content(id)
            // One that did not go has nothing to come back from.
            if (content.archived) service.move(false, id, content.rev) else null
        } catch (lost: ReadingProblem) { session.check(lost, service); MobileSession.message(lost) }
        problem = problem ?: failure
    }
    guests?.welcomeBack(items.there)
    refreshLists()
    if (items.there.isNotEmpty()) refreshGuests()
    problem?.let { "没有全部恢复。$it" }
}

/** Moves an article of the service. Returns what went wrong. */
private suspend fun Connection.move(archived: Boolean, id: String, rev: Int): String? {
    try {
        try { writer.setArchived(archived, id, rev) } catch (problem: ReadingProblem) {
            if (!problem.isLost && !problem.isRefusal(409)) throw problem
            // Whether it happened, the service knows.
            if (client.content(id).archived != archived) return if (problem.isLost) "没有收到答复，请重试。" else "这篇刚刚改过，没有移动。请看过最新内容再试。"
        }
    } catch (problem: ReadingProblem) {
        session.check(problem, this)
        return MobileSession.message(problem)
    }
    if (archived && !ended) {
        val key = ShelfItem.Key(ResourceKind.DOC, id)
        pages.remove(key)?.hide()
        forget(key)
    }
    return null
}
