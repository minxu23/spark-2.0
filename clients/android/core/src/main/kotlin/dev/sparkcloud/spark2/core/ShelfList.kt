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
        val order: ShelfOrder = ShelfOrder.NEWEST,
        /** Where the words of the search stand, by article. */
        val hits: Map<ShelfItem.Key, ShelfHit> = emptyMap(),
        /** The search found more than it shows. */
        val isCut: Boolean = false,
        /** The state of the library that the answer shows. */
        val change: Int = 0,
    ) {
        val hasMore get() = next != null
        /** Whether the rows stand under their days, as opposed to names and results of a search. */
        val hasDays get() = order != ShelfOrder.NAME && query.isEmpty()
        /** The moment that decides the place of a row. */
        fun moment(item: ShelfItem) = if (order == ShelfOrder.PUBLISHED) item.published ?: item.updated else item.updated
    }

    private val _state = MutableStateFlow(State(filter = base))
    val state: StateFlow<State> = _state.asStateFlow()
    private val cursors = mutableSetOf<String>()
    private var round = 0
    private var start = 0L
    private var stamp = 0
    /** What the person looks for, also while the answer is on its way. */
    private var wanted = ""
    private var wantedOrder = ShelfOrder.NEWEST

    /** The person marked or read something since, which can bring articles into this list or take them out. */
    val isStale get() = isSearch && connection.isLocal && state.value.loaded && state.value.change != connection.changes.value || state.value.loaded && state.value.filter.list != ShelfFilter.Collected.ALL && stamp != connection.store.stamp.value

    internal val isSearch get() = wanted.isNotEmpty()

    /** Whether the list is the answer to this search, and no other one is on its way. */
    fun answers(query: String, order: ShelfOrder = state.value.order) =
        state.value.let { it.loaded && it.problem == null && it.query == query && it.order == order } && wanted == query && wantedOrder == order

    /** Reads the first page. The current list stays until the new one arrives. */
    suspend fun reload(query: String = wanted, now: Instant = Instant.now(), order: ShelfOrder = wantedOrder) {
        round += 1
        wanted = query
        wantedOrder = if (connection.isLocal && !onlyToday) order else ShelfOrder.NEWEST
        load(query, "", if (onlyToday) week(now) else 0, round, wantedOrder)
    }

    /** Rows of the earlier choice leave at once, so they never stand under the new one. */
    suspend fun choose(filter: ShelfFilter) {
        if (filter == state.value.filter) return
        _state.update { State(query = it.query, filter = filter, order = it.order) }
        reload()
    }

    suspend fun loadMore() {
        val now = state.value
        if (now.loading || now.next == null) return
        load(now.query, now.next, start, round, now.order)
    }

    /** Yesterday's list must not stay under the title of today. */
    suspend fun refreshAfterMidnight(now: Instant = Instant.now()) {
        if (onlyToday && state.value.loaded && start != week(now)) reload(now = now)
    }

    internal fun remove(key: ShelfItem.Key) = _state.update { old -> old.copy(items = old.items.filter { it.key != key }) }

    private suspend fun load(query: String, after: String, start: Long, round: Int, order: ShelfOrder) {
        if (connection.ended) return
        _state.update { it.copy(loading = true, problem = null) }
        val before = state.value
        val stamp = connection.store.stamp.value
        val change = connection.changes.value
        val asked = connection.session.now()
        try {
            val page = connection.client.shelf(query, start, after, before.filter, order)
            var rows = page.items
            var next = page.next
            // Something arrived in the library of this phone while the person was further down. The place must not be lost.
            val shown = if (after.isEmpty() && connection.isLocal && before.loaded && query == before.query && order == before.order && start == this.start) before.items.size else 0
            while (rows.size < shown && next != null && round == this.round) {
                val more = connection.client.shelf(query, start, next, before.filter, order)
                rows = rows + more.items
                next = more.next?.takeIf { it != next }
            }
            if (round != this.round || connection.ended) return
            connection.remember(rows, asked)
            if (after.isEmpty()) {
                cursors.clear()
                this.start = start
                this.stamp = stamp
            }
            _state.update { old ->
                val items = (if (after.isEmpty()) emptyList() else old.items) + rows
                // A repeated cursor would go round for ever.
                State(items.distinctBy { it.key }, loaded = true, query = query, filter = old.filter, next = next?.takeIf(cursors::add), order = order,
                      hits = page.hits.associateBy { ShelfItem.Key(ResourceKind.DOC, it.id) }, isCut = page.isCut, change = if (after.isEmpty()) change else old.change)
            }
        } catch (stopped: CancellationException) {
            if (round == this.round) {
                wanted = state.value.query
                wantedOrder = state.value.order
                _state.update { it.copy(loading = false) }
            }
            throw stopped
        } catch (problem: ReadingProblem) {
            if (round != this.round) return
            val words = MobileSession.message(problem)
            _state.update { if (problem.hidesContent) State(problem = words, query = it.query, filter = it.filter, order = it.order) else it.copy(loading = false, problem = words) }
            connection.session.check(problem, connection)
        }
    }

    internal companion object {
        /** 「今天」 shows a week, day by day, as in Spark 1.0. */
        fun week(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Long = now.atZone(zone).toLocalDate().minusDays(6).atStartOfDay(zone).toEpochSecond()

        /** Local midnight, as the service only knows moments. */
        fun midnight(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Long =
            now.atZone(zone).toLocalDate().atStartOfDay(zone).toEpochSecond()
    }
}
