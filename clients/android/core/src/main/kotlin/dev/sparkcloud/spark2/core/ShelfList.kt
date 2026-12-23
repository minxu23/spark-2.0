package dev.sparkcloud.spark2.core

import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** A list the service sends page by page, newest first. */
class ShelfList internal constructor(val onlyToday: Boolean, private val connection: Connection) {
    data class State(
        val items: List<ShelfItem> = emptyList(),
        val loading: Boolean = false,
        /** The first page has arrived, so an empty list means that there is nothing. */
        val loaded: Boolean = false,
        val problem: String? = null,
        /** The words of the list on screen, which may lag behind the search field. */
        val query: String = "",
        internal val next: String? = null,
    ) {
        val hasMore get() = next != null
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val cursors = mutableSetOf<String>()
    private var round = 0
    private var start = 0L

    /** Reads the first page. The current list stays until the new one arrives. */
    suspend fun reload(query: String = state.value.query, now: Instant = Instant.now()) {
        round += 1
        load(query, "", if (onlyToday) midnight(now) else 0, round)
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
        try {
            val page = connection.client.shelf(query, start, after)
            if (round != this.round || connection.ended) return
            if (after.isEmpty()) {
                cursors.clear()
                this.start = start
            }
            _state.update { old ->
                val items = (if (after.isEmpty()) emptyList() else old.items) + page.items
                // A repeated cursor would go round for ever.
                State(items.distinctBy { it.key }, loaded = true, query = query, next = page.next?.takeIf(cursors::add))
            }
        } catch (stopped: CancellationException) {
            if (round == this.round) _state.update { it.copy(loading = false) }
            throw stopped
        } catch (problem: ReadingProblem) {
            if (round != this.round) return
            val words = MobileSession.message(problem)
            _state.update { if (problem.hidesContent) State(problem = words, query = it.query) else it.copy(loading = false, problem = words) }
            connection.session.check(problem, connection)
        }
    }

    internal companion object {
        /** Local midnight, as the service only knows moments. */
        fun midnight(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Long =
            now.atZone(zone).toLocalDate().atStartOfDay(zone).toEpochSecond()
    }
}
