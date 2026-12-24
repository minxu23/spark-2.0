package dev.sparkcloud.spark2.core

import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** A list the service sends page by page, newest first. */
class ShelfList internal constructor(
    val onlyToday: Boolean, private val connection: Connection,
    /** What this list always keeps to, such as one category. */
    val base: ShelfFilter = ShelfFilter(),
) {
    data class State(
        val items: List<ShelfItem> = emptyList(),
        val loading: Boolean = false,
        /** The first page has arrived, so an empty list means that there is nothing. */
        val loaded: Boolean = false,
        val problem: String? = null,
        /** The words of the list on screen, which may lag behind the search field. */
        val query: String = "",
        val filter: ShelfFilter = ShelfFilter(),
        internal val next: String? = null,
    ) {
        val hasMore get() = next != null
    }

    private val _state = MutableStateFlow(State(filter = base))
    val state: StateFlow<State> = _state.asStateFlow()
    private val cursors = mutableSetOf<String>()
    private var round = 0
    private var start = 0L
    private var stamp = 0
    /** What the person looks for, also while the answer is on its way. */
    private var wanted = ""

    /** The person marked or read something since, which can bring articles into this list or take them out. */
    val isStale get() = state.value.loaded && state.value.filter.list != ShelfFilter.Collected.ALL && stamp != connection.store.stamp.value

    /** Whether the list is the answer to this search, and no other one is on its way. */
    fun answers(query: String) = state.value.let { it.loaded && it.problem == null && it.query == query } && wanted == query

    /** Reads the first page. The current list stays until the new one arrives. */
    suspend fun reload(query: String = wanted, now: Instant = Instant.now()) {
        round += 1
        wanted = query
        load(query, "", if (onlyToday) midnight(now) else 0, round)
    }

    /** Rows of the earlier choice leave at once, so they never stand under the new one. */
    suspend fun choose(filter: ShelfFilter) {
        if (filter == state.value.filter) return
        _state.update { State(query = it.query, filter = filter) }
        reload()
    }

    suspend fun loadMore() {
        val now = state.value
        if (now.loading || now.next == null) return
        load(now.query, now.next, start, round)
    }

    /** Yesterday's list must not stay under the title of today. */
    suspend fun refreshAfterMidnight(now: Instant = Instant.now()) {
        if (onlyToday && state.value.loaded && start != midnight(now)) reload(now = now)
    }

    internal fun remove(key: ShelfItem.Key) = _state.update { old -> old.copy(items = old.items.filter { it.key != key }) }

    private suspend fun load(query: String, after: String, start: Long, round: Int) {
        if (connection.ended) return
        _state.update { it.copy(loading = true, problem = null) }
        val before = state.value
        val stamp = connection.store.stamp.value
        try {
            val page = connection.client.shelf(query, start, after, before.filter)
            var rows = page.items
            var next = page.next
            // Something arrived in the library of this phone while the person was further down. The place must not be lost.
            val shown = if (after.isEmpty() && connection.isLocal && before.loaded && query == before.query && start == this.start) before.items.size else 0
            while (rows.size < shown && next != null && round == this.round) {
                val more = connection.client.shelf(query, start, next, before.filter)
                rows = rows + more.items
                next = more.next?.takeIf { it != next }
            }
            if (round != this.round || connection.ended) return
            if (after.isEmpty()) {
                cursors.clear()
                this.start = start
                this.stamp = stamp
            }
            _state.update { old ->
                val items = (if (after.isEmpty()) emptyList() else old.items) + rows
                // A repeated cursor would go round for ever.
                State(items.distinctBy { it.key }, loaded = true, query = query, filter = old.filter, next = next?.takeIf(cursors::add))
            }
        } catch (stopped: CancellationException) {
            if (round == this.round) {
                wanted = state.value.query
                _state.update { it.copy(loading = false) }
            }
            throw stopped
        } catch (problem: ReadingProblem) {
            if (round != this.round) return
            val words = MobileSession.message(problem)
            _state.update { if (problem.hidesContent) State(problem = words, query = it.query, filter = it.filter) else it.copy(loading = false, problem = words) }
            connection.session.check(problem, connection)
        }
    }

    internal companion object {
        /** Local midnight, as the service only knows moments. */
        fun midnight(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Long =
            now.atZone(zone).toLocalDate().atStartOfDay(zone).toEpochSecond()
    }
}
