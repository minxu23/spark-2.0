package dev.sparkcloud.spark2.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** One answer that a screen shows and asks for again. */
class Remote<T : Any> internal constructor(private val connection: Connection, private val fetch: suspend (ReadingClient) -> T) {
    data class State<T>(val value: T? = null, val loading: Boolean = false, val problem: String? = null)

    private val _state = MutableStateFlow(State<T>())
    val state: StateFlow<State<T>> = _state.asStateFlow()
    private var round = 0

    suspend fun load() {
        if (connection.ended) return
        round += 1
        val mine = round
        _state.update { it.copy(loading = true, problem = null) }
        try {
            val new = fetch(connection.client)
            if (mine == round && !connection.ended) _state.value = State(new)
        } catch (stopped: CancellationException) {
            if (mine == round) _state.update { it.copy(loading = false) }
            throw stopped
        } catch (problem: ReadingProblem) {
            if (mine != round) return
            _state.update { State(if (problem.hidesContent) null else it.value, problem = MobileSession.message(problem)) }
            connection.session.check(problem, connection)
        }
    }
}
