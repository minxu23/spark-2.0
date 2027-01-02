package dev.sparkcloud.spark2.core

import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext

/*
 * The subscriptions of this phone and of the person's own Mac, kept alike when the person wants that. The rules are those of `MacFeeds.swift`.
 *
 * Nothing is ever taken for left because it is missing. Either side says by name what a person left, so a new and empty phone,
 * a list that was lost and one that cannot be read all take nothing away from the other side.
 */

/** With the switch off, both sides keep what they have. When it goes on again, the lists are joined anew. */
fun MacSync.setSyncsFeeds(on: Boolean) {
    if (!load() || on == contents.syncsFeeds) return
    forgetFeeds()
    contents.syncsFeeds = on
    tellFeeds(MacSync.FeedState(isOn = on))
    try { save() } catch (_: LocalLibrary.Problem) { tellFeeds(MacSync.FeedState(isOn = on, problem = "这个选择没有存下，请检查剩余空间。")) }
}

private fun MacSync.tellFeeds(new: MacSync.FeedState) = _state.update { it.copy(feeds = new) }

internal fun MacSync.forgetFeeds() {
    contents.syncsFeeds = false
    contents.feeds = mutableMapOf()
    contents.feedsLeft = emptyList()
    contents.shorts.clear()
    tellFeeds(MacSync.FeedState())
}

/** The person left it here. */
internal fun MacSync.left(feed: Feed) {
    if (!load() || !contents.syncsFeeds) return
    val agreed = contents.feeds.remove(feed.id)?.ifEmpty { null } ?: return
    contents.feedsLeft += listOf(agreed + keys(feed))
    _state.update { it.copy(feeds = it.feeds.copy(shared = agreedCount)) }
    try { save() } catch (_: LocalLibrary.Problem) { _state.update { it.copy(feeds = it.feeds.copy(problem = "退订没有存下，Mac 上可能还在。请检查剩余空间。")) } }
}

/** Whether leaving it here leaves it on the Mac as well. */
fun MacSync.isShared(feed: Feed) = contents.syncsFeeds && !contents.feeds[feed.id].isNullOrEmpty()

/** One that the Mac did not take is kept without an address. It is neither offered again nor left because of what a person once left there. */
private val MacSync.agreedCount get() = contents.feeds.count { it.value.isNotEmpty() }

private fun keys(feed: Feed) = listOfNotNull(feed.address, feed.feed).map(FeedKey::of).toSet()
private fun isSecret(feed: Feed) = listOfNotNull(feed.address, feed.feed).any(PrivateAddress::looks)
private fun keys(row: MacShare.Feed) = row.addresses.map(FeedKey::of).toSet()
private fun Set<String>.meets(other: Set<String>) = any { it in other }

/** Its addresses here and those that the Mac knew it by. */
private fun MacSync.known(feed: Feed) = keys(feed) + contents.feeds[feed.id].orEmpty()

/** Someone may leave it while the Mac answers. */
private fun MacSync.agree(own: Subscriptions, feed: Feed, keys: Set<String>) {
    val now = own.state.value.feeds.firstOrNull { it.id == feed.id }
    if (now == null) contents.feedsLeft += listOf(keys(feed) + keys) else contents.feeds[now.id] = known(now) + keys
}

internal suspend fun MacSync.feeds(client: MacClient) {
    val own = session.subscriptions ?: return
    if (!contents.syncsFeeds || !own.open()) return
    suspend fun ask(change: MacShare.FeedChange): MacShare.Feeds = client.call("feeds", payload(change))
    try {
        var answer = ask(MacShare.FeedChange())
        if (!contents.syncsFeeds) return
        // Compared once, because this goes on every minute and there may be hundreds.
        val there = HashSet<String>()
        val said = HashSet<String>()
        for (row in answer.feeds) {
            val addresses = keys(row)
            there.addAll(addresses)
            if (row.shorts != null) said.addAll(addresses)
        }
        fun isThere(keys: Set<String>) = keys.meets(there)

        // What a person left on the Mac or on another device.
        val gone = answer.gone.map(FeedKey::of).toSet()
        for (feed in own.state.value.feeds) {
            if (!isShared(feed)) continue
            val keys = known(feed)
            if (isThere(keys) || !gone.meets(keys)) continue
            withContext(NonCancellable) { own.remove(feed.id, tells = false) }
            if (own.state.value.feeds.none { it.id == feed.id }) contents.feeds -= feed.id
        }

        // What a person did here. One whose feed is still to be found waits, because the Mac may have it under that address.
        val left = contents.feedsLeft
        val here = own.state.value.feeds.flatMapTo(HashSet()) { known(it) }
        val gives = left.filter { isThere(it) && !it.meets(here) }
        // In the words of the Mac, which may write a sign in an address in another way.
        val remove = answer.feeds.filter { row -> gives.any { it.meets(keys(row)) } }.map { it.addresses }
        val new = own.state.value.feeds.filter { !it.paused && it.id !in contents.feeds && (it.feed != null || it.failure != null) && !isSecret(it) && !isThere(known(it)) }
        val offered = new.map { it.id }.toSet()
        val choices = own.state.value.feeds.filter { feed ->
            val mine = feed.shortsChoice ?: return@filter false
            val agreed = contents.shorts[feed.id]
            val addresses = known(feed)
            mine != agreed && !isSecret(feed) && isThere(addresses) &&
                (agreed != null || mine || !addresses.meets(said))
        }
        if (remove.isNotEmpty() || new.isNotEmpty() || choices.isNotEmpty()) {
            answer = ask(MacShare.FeedChange(
                add = new.map {
                    MacShare.Feed(listOfNotNull(it.feed, it.address), it.title, it.kind, it.group, it.skipsShorts,
                        shortsChosen = it.shortsChoice != null || it.macShorts != null)
                },
                remove = remove,
                shorts = choices.map { MacShare.FeedChange.Shorts(known(it).sorted(), it.skipsShorts) }.ifEmpty { null }
            ))
            // Turned off meanwhile.
            if (!contents.syncsFeeds) return
            // The Mac may keep one to itself or not take it. It is not offered again and again.
            val taken = answer.feeds.flatMapTo(HashSet()) { keys(it) }
            for (feed in new) when {
                known(feed).meets(taken) -> agree(own, feed, emptySet())
                own.state.value.feeds.any { it.id == feed.id } -> contents.feeds[feed.id] = emptySet()
            }
        }
        // What was left while the Mac answered waits for the next round.
        contents.feedsLeft = contents.feedsLeft.drop(left.size)

        var isNew = false
        withContext(NonCancellable) {
            val places = HashMap<String, Feed>()
            for (feed in own.state.value.feeds) for (key in known(feed)) places.putIfAbsent(key, feed)
            val followed = HashSet<String>()
            val chosen = HashSet<String>()
            for (row in answer.feeds) {
                val keys = keys(row)
                val same = keys.firstNotNullOfOrNull { places[it] }
                if (same != null) {
                    // Two rows of the Mac may be one source here. Only the first is followed, or they would take turns.
                    if (row.manual != null && followed.add(same.id)) own.follow(same.id, row.manual, same.id in offered)
                    if (chosen.add(same.id)) {
                        val last = contents.shorts[same.id]
                        val turned = row.shortsChosen == null && !row.skipsShorts && last == true
                        val shorts = if (turned) false else row.shorts
                        if (shorts != null && (shorts == last || own.followShorts(same.id, shorts))) {
                            contents.shorts[same.id] = shorts
                        }
                    }
                    agree(own, same, keys)
                } else if (contents.feedsLeft.none { it.meets(keys) }) own.bring(row)?.let {
                    // Turned off while it was written.
                    if (!contents.syncsFeeds) return@withContext
                    chosen.add(it.id)
                    it.macShorts?.let { shorts -> contents.shorts[it.id] = shorts }
                    agree(own, it, keys)
                    for (key in keys) places[key] = it
                    isNew = true
                }
            }
        }
        if (!contents.syncsFeeds) return
        // From this first look on, whatever is newer comes in.
        if (isNew) session.work { own.checkIfDue() }
        val feeds = own.state.value.feeds
        contents.feeds.keys.retainAll(feeds.map { it.id }.toSet())
        contents.shorts.keys.retainAll(contents.feeds.keys)
        tellFeeds(MacSync.FeedState(true, agreedCount, answer.secret, feeds.count { isSecret(it) && !isShared(it) }, answer.unreadable))
        save()
    } catch (problem: ReadingProblem) {
        val words = when {
            problem.isRefusal(404) -> "Mac 上的 Spark 还不会同步订阅，请先更新它。"
            // While the Mac collects, its list stays as it is. The next round asks again.
            problem.isRefusal(503) -> if (problem.reason == "busy") "Mac 正在收录或整理，结束后会接着同步订阅。" else "Mac 上的订阅现在读不出来，两边都没有动。"
            else -> throw problem
        }
        _state.update { it.copy(feeds = it.feeds.copy(problem = words)) }
    }
}

/**
 * The same article came from a subscription here before the Mac handed it over. The one that nobody worked on goes into the trash,
 * and that it was read, and how far, goes on with the other.
 */
internal suspend fun MacSync.replace(new: MacShare.Article) {
    val store = session.openLibrary()?.store ?: return
    val old = library.twin(new) ?: return
    if (!store.isReadable() || MacSync.isTouched(old, store.states()[old.id])) return
    // Work that the person waits for, or words that were heard here.
    if (old.hasWords || session.episodes?.state?.value?.job(old.id)?.isOpen == true) return
    val was = store.record(ShelfItem.Key(ResourceKind.DOC, old.id))
    library.setArchived(old.id, true)
    if (was.read != null || was.moved != null || was.stayed != null) store.change(ShelfItem.Key(ResourceKind.DOC, new.id), tells = false) {
        it.copy(read = was.read, moved = was.moved, stayed = was.stayed, section = was.section, places = was.places, part = was.part)
    }
}
