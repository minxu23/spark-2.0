package dev.sparkcloud.spark2.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext

/** One open article or episode draft. */
class ReaderPage internal constructor(val item: ShelfItem, private val connection: Connection) {
    enum class Pictures { NONE, LOADING, FAILED, READY }

    /** Compared by identity in the flow: every change makes a new one. */
    class State internal constructor(
        val document: ReaderDocument? = null,
        val loading: Boolean = false,
        val problem: String? = null,
        val section: ReadingSection = ReadingSection.BODY,
        internal val blocks: Map<ReadingSection, List<ArticleBlock>> = emptyMap(),
        val pictures: Pictures = Pictures.NONE,
        val files: Map<String, ByteArray> = emptyMap(),
    ) {
        /** The drafts that have text, in reading order. */
        val sections get() = ReadingSection.entries.filter { !blocks[it].isNullOrEmpty() }
        val current get() = blocks[section].orEmpty()

        internal fun copy(
            document: ReaderDocument? = this.document, loading: Boolean = this.loading, problem: String? = this.problem,
            section: ReadingSection = this.section, blocks: Map<ReadingSection, List<ArticleBlock>> = this.blocks,
            pictures: Pictures = this.pictures, files: Map<String, ByteArray> = this.files,
        ) = State(document, loading, problem, section, blocks, pictures, files)
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    /** The first visible block of each draft. */
    private val places = mutableMapOf<ReadingSection, Int>()

    fun place(section: ReadingSection): Int? = places[section]
    fun keepPlace(section: ReadingSection, block: Int) { if (state.value.document != null) places[section] = block }

    fun show(section: ReadingSection) {
        if (section in state.value.sections) _state.update { it.copy(section = section) }
    }

    /** Also asks again for a page that was read before, because its owner may have changed or withdrawn it. */
    suspend fun open() {
        if (connection.ended || state.value.loading) return
        _state.update { it.copy(loading = true, problem = null) }
        try {
            val new = connection.client.reader(item.key)
            val old = state.value.document
            if (new == old) return
            val parsed = withContext(connection.session.background) {
                mapOf(ReadingSection.SUMMARY to new.summary, ReadingSection.BODY to new.body)
                    .mapValues { ArticleBlock.parse(it.value, new.title) }
            }
            if (connection.ended) return
            val changed = old != null && old.rev != new.rev
            if (changed) places.clear()
            val now = state.value
            val next = State(new, loading = true, section = now.section, blocks = parsed,
                             pictures = if (changed) Pictures.NONE else now.pictures, files = if (changed) emptyMap() else now.files)
            // Start where another device stopped. This device does not report its own place yet.
            val wanted = if (old == null) new.section else now.section
            val section = if (wanted in next.sections) wanted else next.sections.firstOrNull() ?: ReadingSection.BODY
            if (old == null && new.paragraph > 0 && section == new.section) {
                val block = parsed.getValue(section).indexOfFirst { it.paragraph >= new.paragraph }
                if (block >= 0) places[section] = block
            }
            _state.value = next.copy(section = section)
        } catch (problem: ReadingProblem) {
            failed(problem)
        } finally {
            _state.update { it.copy(loading = false) }
        }
    }

    private suspend fun failed(problem: ReadingProblem) {
        val words = MobileSession.message(problem)
        if (problem.hidesContent) {
            // Nothing of it may stay readable.
            places.clear()
            _state.value = State(problem = words)
            connection.forget(item.key)
        } else {
            _state.update { it.copy(problem = words) }
        }
        connection.session.check(problem, connection)
    }

    /** Attachments come with the whole document, up to about 14 MB, so only an article with pictures asks for them. */
    suspend fun loadPictures() {
        val before = state.value
        val document = before.document ?: return
        if (connection.ended || before.pictures !in listOf(Pictures.NONE, Pictures.FAILED) || !showsPictures) return
        _state.update { it.copy(pictures = Pictures.LOADING) }
        try {
            val found = connection.client.attachments(document.id, document.rev)
            if (connection.ended || state.value.document?.rev != document.rev) return
            _state.update { it.copy(pictures = Pictures.READY, files = found) }
        } catch (stopped: CancellationException) {
            _state.update { it.copy(pictures = Pictures.FAILED) }
            throw stopped
        } catch (problem: ReadingProblem) {
            _state.update { it.copy(pictures = Pictures.FAILED) }
            when {
                problem.status == 409 -> open()
                problem.hidesContent -> failed(problem)
                else -> connection.session.check(problem, connection)
            }
        }
    }

    internal val showsPictures: Boolean
        get() = item.kind == ResourceKind.DOC && state.value.blocks.values.flatten().any {
            it.kind is ArticleBlock.Kind.Image && ArticleBlock.attachment(it.kind.source) != null
        }
}
