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
class DocumentEditor internal constructor(private val id: String, private val connection: Connection, private val library: LocalLibrary, private val remote: Boolean = false) {
    data class State(
        val title: String = "", val body: String = "", val ready: Boolean = false, val saving: Boolean = false, val problem: String? = null,
        /** The text of the web page arrived, or another window saved, since this was opened. */
        val conflict: Boolean = false,
        /** The words on the screen are those of an earlier time that were not saved. */
        val resumed: Boolean = false,
        /** The article to show. */
        val saved: String? = null, val shared: Boolean = false,
        val latest: LocalLibrary.Content? = null, val baseRevision: Int? = null, val sourceMissing: Boolean = false, val copyNeedsTextOnly: Boolean = false,
    )

    @Serializable
    private data class Draft(val base: Int, val title: String, val body: String, val document: String? = null,
                             val attachments: Map<String, String>? = null)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private var original = LocalLibrary.Content("", "", 0)
    private var base = 0
    private val file = if (!remote) library.draft(id) else File(remoteDrafts(connection, library),
        fingerprint(id.toByteArray()) + ".json")
    private var shared = false
    private var attachmentDigests: Map<String, String>? = null
    private var attachmentsAtOpen: List<DocumentContent.Attachment>? = null
    private var keeping: Job? = null

    val isChanged get() = state.value.let { it.ready && it.saved == null && (it.title != original.title || it.body != original.body) }

    suspend fun open() {
        if (state.value.ready) return
        val kept = try { file.contents() } catch (_: IOException) {
            return _state.update { it.copy(problem = "上次没有保存的修改暂时读不出来，内容还在。请稍后再试。") }
        }
        val draft = kept?.let { decodeOrNull<Draft>(String(it)) }
        if (remote && draft != null && draft.document != id) {
            return _state.update { it.copy(problem = "草稿与当前文章不匹配。草稿已保留，未载入。") }
        }
        if (kept != null && draft == null) file.renameTo(File(file.path + ".kept"))
        try {
            if (remote) {
                val current = readRemote()
                original = LocalLibrary.Content(current.title, current.body.orEmpty(), current.rev)
                shared = current.shared == true
                if (draft == null || draft.base == current.rev ||
                    (draft.title.trim() == current.title && draft.body == current.body)) {
                    attachmentsAtOpen = current.attachments.orEmpty()
                    attachmentDigests = current.attachments.orEmpty().associate { it.name to it.sha256 }
                } else attachmentDigests = draft.attachments
            } else original = library.content(id)
        } catch (problem: ReadingProblem) {
            connection.session.check(problem, connection)
            if (draft != null && connection.session.connection.value === connection && !connection.ended &&
                (problem.kind == ReadingProblem.Kind.UNREACHABLE || problem.isLost || (remote && problem.isRefusal(404)))) {
                base = draft.base
                attachmentDigests = draft.attachments
                original = LocalLibrary.Content("", "", base)
                val missing = problem.isRefusal(404)
                _state.value = State(draft.title, draft.body, ready = true,
                    problem = if (missing) "服务原文已不在，可以把草稿正文另存到本机。" else "当前离线，可以继续写草稿。联网后才能保存到服务。",
                    resumed = true, baseRevision = base, sourceMissing = missing)
                return
            }
            return _state.update { it.copy(problem = MobileSession.message(problem)) }
        } catch (problem: LocalLibrary.Problem) {
            return _state.update { it.copy(problem = problem.words) }
        }
        val recovered = remote && draft != null && draft.title.trim() == original.title && draft.body == original.body
        if (recovered) file.delete()
        val pending = draft.takeUnless { recovered }
        base = pending?.base ?: original.rev
        val changed = pending != null && pending.base != original.rev
        _state.value = State(pending?.title ?: original.title, pending?.body ?: original.body, ready = true, resumed = pending != null,
                             conflict = changed, shared = shared, latest = original.takeIf { changed }, baseRevision = base.takeIf { remote })
    }

    fun change(title: String = state.value.title, body: String = state.value.body) {
        // What is typed while the words are on their way would be in neither.
        if (!state.value.ready || state.value.saving || state.value.saved != null) return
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
            file.replace(json.encodeToString(Draft(base, now.title, now.body, id.takeIf { remote }, attachmentDigests)).toByteArray())
            true
        } catch (_: IOException) {
            _state.update { it.copy(problem = "没保存的修改没有存进这台手机，请先不要离开。") }
            false
        }
    }

    fun discard() {
        keeping?.cancel()
        file.delete()
        attachmentDigests = null
        attachmentsAtOpen = null
        _state.value = State()
    }

    private suspend fun readRemote(): DocumentContent {
        if (connection.ended || connection.session.connection.value !== connection || !connection.info.mayWrite) {
            throw ReadingProblem(ReadingProblem.Kind.REFUSED, 403)
        }
        val current = connection.client.content(id)
        if (current.id != id || current.owner != connection.info.member || current.body == null ||
            connection.ended || connection.session.connection.value !== connection) {
            throw ReadingProblem(ReadingProblem.Kind.REFUSED, 403)
        }
        if (current.archived) throw ReadingProblem(ReadingProblem.Kind.REFUSED, 404)
        if ((connection.info.reports.version == 1 && connection.client.isReport(id)) ||
            connection.ended || connection.session.connection.value !== connection) {
            throw ReadingProblem(ReadingProblem.Kind.REFUSED, 403)
        }
        return current
    }

    suspend fun save(confirmUnshare: Boolean = false) = store {
        val draft = state.value
        if (!remote) library.save(id, base, draft.title, draft.body)
        else {
            val current = readRemote()
            if (current.title != draft.title.trim() || current.body != draft.body) {
                if (current.rev != base) return@store conflict(current)
                if (current.shared == true && !confirmUnshare) {
                    _state.update { it.copy(shared = true, problem = "这篇资料正在共享，保存会停止共享。请确认后再保存。") }
                    return@store null
                }
                if (!keep()) return@store null
                val authority = connection.client.capabilities()
                if (!authority.paired || !authority.mayWrite || authority.member != connection.info.member ||
                    authority.workspace != connection.info.workspace || authority.service != connection.info.service ||
                    connection.session.connection.value !== connection || connection.ended
                ) throw ReadingProblem(ReadingProblem.Kind.REFUSED, 403)
                val request = fingerprint(json.encodeToString(listOf(id, base.toString(), draft.title.trim(), draft.body)).toByteArray())
                connection.writer.save(id, base, draft.title.trim(), draft.body, files = null, request = request)
            }
        }
        id
    }

    private fun conflict(current: DocumentContent): String? {
        _state.update { it.copy(conflict = true, latest = LocalLibrary.Content(current.title, current.body.orEmpty(), current.rev)) }
        return null
    }

    /** Leaves the article alone, and stores these words as an article of their own. */
    suspend fun saveCopy(textOnly: Boolean = false) = store {
        val draft = state.value
        if (!remote) library.duplicate(id, draft.title, draft.body)
        else {
            val current = try { readRemote() } catch (problem: ReadingProblem) {
                if (!draft.sourceMissing || !problem.isRefusal(404)) throw problem
                null
            }
            val attachments = when {
                textOnly || draft.sourceMissing -> emptyList()
                attachmentsAtOpen != null -> attachmentsAtOpen.orEmpty()
                current != null && (current.rev == base ||
                    current.attachments.orEmpty().associate { it.name to it.sha256 } == attachmentDigests) -> current.attachments.orEmpty()
                else -> {
                    _state.update { it.copy(copyNeedsTextOnly = true, problem = "服务当前附件与草稿基准无法核对，可选择只另存正文。") }
                    return@store null
                }
            }
            val files = attachments.map { file ->
                val bytes = try { java.util.Base64.getDecoder().decode(file.data) } catch (_: IllegalArgumentException) {
                    throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
                }
                if (fingerprint(bytes) != file.sha256) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
                NamedFile(file.name, bytes)
            }
            library.collect(Clip(draft.title.trim(), text = draft.body, files = files), keepBody = true)
        }
    }

    private suspend fun store(write: suspend () -> String?) = connection.whole {
        val now = state.value
        if (!now.ready || now.saving || now.saved != null) return@whole
        val fault = when {
            now.title.isBlank() -> "请先写标题。"
            !SparkText.hasVisibleText(now.body) -> "正文不能为空。不要这篇的话，可以移到废纸篓。"
            else -> null
        }
        if (fault != null) return@whole _state.update { it.copy(problem = fault) }
        _state.update { it.copy(saving = true, problem = null) }
        try {
            val saved = write() ?: return@whole _state.update { it.copy(saving = false) }
            keeping?.cancel()
            file.delete()
            _state.update { it.copy(saving = false, saved = saved, conflict = false) }
            if (remote && saved != id) connection.session.openLibrary()?.changed(saved)
            else connection.changed(saved)
        } catch (problem: ReadingProblem) {
            if (remote && problem.isRefusal(409)) {
                val current = try { readRemote() } catch (_: ReadingProblem) { null }
                current?.let(::conflict)
                _state.update { it.copy(saving = false, conflict = true, problem = "服务上的文章已变更。") }
            } else if (remote && problem.isRefusal(404)) {
                _state.update { it.copy(saving = false, sourceMissing = true, problem = "服务原文已不在，可以把草稿正文另存到本机。") }
            } else {
                connection.session.check(problem, connection)
                _state.update { it.copy(saving = false, problem = MobileSession.message(problem)) }
            }
            keep()
        } catch (problem: LocalLibrary.Problem) {
            _state.update { it.copy(saving = false, conflict = it.conflict || problem.kind == LocalLibrary.Problem.Kind.CHANGED,
                                    copyNeedsTextOnly = it.copyNeedsTextOnly || remote && problem.kind in setOf(LocalLibrary.Problem.Kind.TOO_LARGE, LocalLibrary.Problem.Kind.TOO_MANY),
                                    problem = problem.words.takeIf { problem.kind != LocalLibrary.Problem.Kind.CHANGED }) }
            keep()
        }
    }

    data class ServiceDraft(val id: String, val title: String)

    companion object {
        private fun remoteDrafts(connection: Connection, library: LocalLibrary): File {
            val identity = listOf(connection.service.key, connection.info.workspace, connection.info.member, connection.route.place)
            val folder = fingerprint(json.encodeToString(identity).toByteArray())
            return File(library.root, "ServiceDrafts/$folder")
        }

        suspend fun drafts(connection: Connection): List<ServiceDraft> {
            val library = connection.session.library ?: return emptyList()
            fun available() = !connection.ended && !connection.isLocal && connection.info.mayWrite && connection.session.connection.value === connection
            if (!available()) return emptyList()
            val drafts = kotlinx.coroutines.withContext(connection.session.background) {
                remoteDrafts(connection, library).listFiles().orEmpty().filter { it.extension == "json" && it.isFile }
                    .sortedByDescending(File::lastModified).mapNotNull { file ->
                        val entry = try { file.contents()?.let { decodeOrNull<Draft>(String(it)) } }
                            catch (_: IOException) { null }
                        entry?.document?.takeIf { fingerprint(it.toByteArray()) == file.nameWithoutExtension }?.let { ServiceDraft(it, entry.title) }
                    }
            }
            return if (available()) drafts else emptyList()
        }
    }
}

/** The note that is being written before it becomes an article. It survives when Spark is ended. */
class NoteDraft(root: File) {
    private val file = File(root, "note.txt")
    /** Another file must not take the place of one that could not be read. */
    private var readable = true
    var text: String = try { file.contents()?.let { String(it) }.orEmpty() } catch (_: IOException) { readable = false; "" }
        private set

    /** False when the words are only on the screen. */
    fun set(words: String): Boolean {
        text = words
        if (!readable) return false
        return try {
            if (words.isEmpty()) file.delete() else { file.parentFile.makeFolder(); file.replace(words.toByteArray()) }
            true
        } catch (_: IOException) { false }
    }

    companion object {
        /** The first line that says something, 30 characters of it as in Spark 1.0. */
        fun title(text: String): String = text.lineSequence().map { ArticleText.plain(it.take(400)).trim { sign -> sign in "#>-* " } }.firstOrNull { it.isNotEmpty() }.orEmpty().firstPoints(30)
    }
}
