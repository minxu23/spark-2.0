package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** Changes one article of this phone. What is not saved yet is kept beside it, also when the app ends. */
class DocumentEditor internal constructor(private val id: String, private val connection: Connection, private val library: LocalLibrary) {
    data class State(
        val title: String = "", val body: String = "", val ready: Boolean = false, val saving: Boolean = false, val problem: String? = null,
        /** The text of the web page arrived, or another window saved, since this was opened. */
        val conflict: Boolean = false,
        /** The words on the screen are those of an earlier time that were not saved. */
        val resumed: Boolean = false,
        /** The article to show. */
        val saved: String? = null,
    )

    @Serializable
    private data class Draft(val base: Int, val title: String, val body: String)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private var original = LocalLibrary.Content("", "", 0)
    private var base = 0
    private val file = File(File(library.root, "Drafts"), "$id.json")
    private var keeping: Job? = null

    val isChanged get() = state.value.let { it.ready && it.saved == null && (it.title != original.title || it.body != original.body) }

    suspend fun open() {
        if (state.value.ready) return
        try {
            original = library.content(id)
        } catch (problem: LocalLibrary.Problem) {
            return _state.update { it.copy(problem = problem.words) }
        }
        val draft = try { file.contents()?.let { decodeOrNull<Draft>(String(it)) } } catch (_: IOException) { null }
        base = draft?.base ?: original.rev
        _state.value = State(draft?.title ?: original.title, draft?.body ?: original.body, ready = true, resumed = draft != null,
                             conflict = draft != null && draft.base != original.rev)
    }

    fun change(title: String = state.value.title, body: String = state.value.body) {
        if (!state.value.ready) return
        _state.update { it.copy(title = title, body = body, problem = null) }
        // Not put off by further typing, so at most a second is ever missing.
        if (keeping?.isActive != true) keeping = connection.session.scope.launch {
            delay(1000)
            keep()
        }
    }

    /** False when what was typed is only in memory. */
    fun keep(): Boolean {
        keeping?.cancel()
        keeping = null
        val now = state.value
        if (!now.ready || now.saved != null) return true
        if (!isChanged) { file.delete(); return true }
        return try {
            file.parentFile.makeFolder()
            file.replace(json.encodeToString(Draft(base, now.title, now.body)).toByteArray())
            true
        } catch (_: IOException) {
            _state.update { it.copy(problem = "没保存的修改没有存进这台手机，请先不要离开。") }
            false
        }
    }

    fun discard() {
        keeping?.cancel()
        file.delete()
        _state.value = State()
    }

    suspend fun save() = store { library.save(id, base, state.value.title, state.value.body); id }

    /** Leaves the article alone, and stores these words as an article of their own. */
    suspend fun saveCopy() = store { library.collect(Clip(state.value.title, text = state.value.body)) }

    private suspend fun store(write: suspend () -> String) {
        val now = state.value
        if (!now.ready || now.saving) return
        val fault = when {
            now.title.isBlank() -> "请先写标题。"
            !SparkText.hasVisibleText(now.body) -> "正文不能为空。不要这篇的话，可以移到废纸篓。"
            else -> null
        }
        if (fault != null) return _state.update { it.copy(problem = fault) }
        _state.update { it.copy(saving = true, problem = null) }
        try {
            val saved = write()
            keeping?.cancel()
            file.delete()
            _state.update { it.copy(saving = false, saved = saved, conflict = false) }
            connection.changed(saved)
        } catch (problem: LocalLibrary.Problem) {
            _state.update { it.copy(saving = false, conflict = problem.kind == LocalLibrary.Problem.Kind.CHANGED,
                                    problem = problem.words.takeIf { problem.kind != LocalLibrary.Problem.Kind.CHANGED }) }
            keep()
        }
    }
}

/** The note that is being written before it becomes an article. It survives when Spark is ended. */
class NoteDraft internal constructor(root: File) {
    private val file = File(root, "note.txt")
    var text: String = try { file.contents()?.let { String(it) }.orEmpty() } catch (_: IOException) { "" }
        private set

    fun set(words: String) {
        text = words
        try { if (words.isEmpty()) file.delete() else { file.parentFile.makeFolder(); file.replace(words.toByteArray()) } } catch (_: IOException) {}
    }

    companion object {
        /** The first line that says something. */
        fun title(text: String): String = text.lineSequence().map { ArticleText.plain(it.take(400)).trim { sign -> sign in "#>-* " } }.firstOrNull { it.isNotEmpty() }.orEmpty().firstPoints(60)
    }
}
