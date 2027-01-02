package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Explicit submissions. Drafts belong to a separate library that never participates in library sync. */
class Inbox internal constructor(private val session: MobileSession, private val root: File) {
    @Serializable
    data class EpisodeOffer(val video: String, val result: String, val allowAudio: Boolean, val paidModel: Boolean,
                            val modelCost: Long, val audioUploadBytes: Long, val remaining: Int,
                            val payer: String? = null, val model: String? = null, val provider: String? = null) {
        val ownModel get() = model?.takeIf { paidModel && payer == "member" && it.isNotBlank() }
        internal val acceptableTerms get() = result == "private" && modelCost == 0L && audioUploadBytes == 0L && (!paidModel || ownModel != null)
        val acceptable get() = acceptableTerms && !allowAudio && remaining > 0
    }

    data class Row(val id: String, val title: String, val address: String?, val revision: Int,
                   val pending: Boolean, val sent: Boolean, val target: String?, val readable: Boolean = true) {
        val video get() = address?.let(WebAddress::video)
    }

    data class Draft(val title: String, val body: String, val files: List<NamedFile>)
    data class Preview internal constructor(val row: Row, val label: String, val episode: EpisodeOffer?,
                                            internal val target: Target)
    @Serializable internal data class Target(val service: String, val workspace: String, val member: String, val place: String)
    @Serializable private data class Submission(val target: Target, val request: String, val episode: EpisodeOffer?,
                                                val revision: Int, val receipt: String? = null)

    private val library = LocalLibrary(File(root, "Drafts"), session.background, clock = session.now)
    private val gate = Mutex()
    private val _rows = MutableStateFlow<List<Row>>(emptyList())
    val rows = _rows.asStateFlow()

    private fun receipt(id: String) = File(root, "submission-$id.json")
    private suspend fun submission(id: String): Submission? = withContext(session.background) {
        receipt(id).contents()?.let { Json.decodeFromString<Submission>(String(it)) }
    }
    private suspend fun record(id: String, submission: Submission) = withContext(session.background) {
        receipt(id).replace(Json.encodeToString(submission).toByteArray())
    }

    suspend fun refresh() = gate.withLock { refreshRows() }

    private suspend fun refreshRows() {
        val current = session.connection.value?.let(::target)
        _rows.value = library.all().asReversed().filterNot { it.archived }.mapNotNull {
            val saved = try { submission(it.id) }
                catch (_: IOException) { return@mapNotNull Row(it.id, "提交记录暂不可读", null, it.rev, false, false, null, false) }
                catch (_: IllegalArgumentException) { return@mapNotNull Row(it.id, "提交记录暂不可读", null, it.rev, false, false, null, false) }
            if (saved != null && saved.target.service != "local" && saved.target != current) null
            else Row(it.id, it.title, it.link, it.rev, saved != null && saved.receipt == null, saved?.receipt != null, saved?.target?.service)
        }
    }

    suspend fun collect(clip: Clip) = gate.withLock {
        val id = library.collect(clip)
        refreshRows()
        id
    }

    suspend fun draft(row: Row): Draft? = gate.withLock {
        if (!row.readable || library.entry(row.id)?.rev != row.revision) return@withLock null
        val saved = try { submission(row.id) }
            catch (_: IOException) { return@withLock null }
            catch (_: IllegalArgumentException) { return@withLock null }
        fun visible() = saved == null || saved.target.service == "local" || saved.target == session.connection.value?.let(::target)
        if (!visible()) return@withLock null
        val whole = library.whole(row.id) ?: return@withLock null
        if (visible()) Draft(whole.title, whole.body, whole.files) else null
    }

    suspend fun edit(row: Row, title: String, body: String) = gate.withLock {
        require(title.isNotBlank() && body.isNotBlank())
        check(submission(row.id) == null)
        library.save(row.id, row.revision, title, body)
        refreshRows()
    }

    suspend fun export(row: Row, open: () -> OutputStream) {
        val draft = checkNotNull(draft(row))
        withContext(session.background) {
            val names = draft.files.map { it.name }
            require(names.all { it.isNotBlank() && it !in listOf(".", "..") && '/' !in it && '\\' !in it && ':' !in it } &&
                names.map(String::lowercase).distinct().size == names.size)
            val article = generateSequence("article.md") { "inbox-$it" }.first { name -> names.none { it.equals(name, true) } }
            ZipOutputStream(open()).use { zip ->
                zip.putNextEntry(ZipEntry(article))
                zip.write(("# " + draft.title + "\n\n" + draft.body).toByteArray())
                zip.closeEntry()
                draft.files.forEach { file ->
                    zip.putNextEntry(ZipEntry(file.name))
                    zip.write(file.data)
                    zip.closeEntry()
                }
            }
        }
    }

    suspend fun keepLocally(row: Row): String = gate.withLock {
        check(submission(row.id) == null)
        val entry = checkNotNull(library.entry(row.id))
        check(entry.rev == row.revision)
        val whole = checkNotNull(library.whole(row.id))
        val local = checkNotNull(session.openLibrary())
        val id = checkNotNull(session.library).collect(Clip(whole.title, text = whole.body, files = whole.files, id = row.id), keepBody = true)
        local.changed(id)
        record(row.id, Submission(Target("local", "", "", ""), row.id, null, entry.rev, id))
        refreshRows()
        id
    }

    private fun target(connection: Connection) = Target(connection.service.key, connection.info.workspace,
        connection.info.member, connection.route.place)

    private suspend fun checked(connection: Connection): Capabilities {
        check(session.connection.value === connection && !connection.ended && !connection.isLocal)
        val info = connection.client.capabilities()
        check(session.connection.value === connection && !connection.ended && info.paired && info.mayWrite &&
            info.service == connection.info.service && info.workspace == connection.info.workspace && info.member == connection.info.member)
        return info
    }

    suspend fun preview(connection: Connection, row: Row, episode: Boolean): Preview = gate.withLock {
        val saved = submission(row.id)
        val target = target(connection)
        check(saved == null || saved.target == target && saved.receipt == null)
        val info = checked(connection)
        val offer = when {
            saved != null -> saved.episode
            episode -> {
                check(info.taskExecution)
                connection.writer.episodeOffer(checkNotNull(row.video))
            }
            else -> null
        }
        Preview(row, "${connection.title} · ${target.workspace} · ${target.member}", offer, target)
    }

    suspend fun submit(connection: Connection, preview: Preview): String = gate.withLock {
        val id = preview.row.id
        val entry = checkNotNull(library.entry(id))
        val saved = submission(id)
        check(preview.target == target(connection) && entry.rev == preview.row.revision)
        if (saved?.receipt != null) {
            check(saved.target == preview.target)
            return@withLock saved.receipt
        }
        val info = checked(connection)
        if (preview.episode != null && saved == null) {
            check(info.taskExecution && preview.episode.acceptable)
            val current = connection.writer.episodeOffer(preview.episode.video)
            check(current == preview.episode)
        }
        val asked = saved ?: Submission(preview.target, "phone-" + UUID.randomUUID(), preview.episode, entry.rev)
        check(asked.target == preview.target && asked.revision == entry.rev && asked.episode == preview.episode)
        // Preserve the exact request across lost replies and process restarts.
        val whole = if (asked.episode == null) checkNotNull(library.whole(id)) else null
        if (saved == null) record(id, asked)
        refreshRows()
        check(session.connection.value === connection && !connection.ended)
        val result = try {
            if (whole == null) {
                val offer = checkNotNull(asked.episode)
                connection.writer.submitEpisode(asked.request, offer.video, offer.ownModel)
            } else {
                val label = if (entry.link == null) "随手记" else "剪藏"
                connection.writer.create(id, whole.title, whole.body, label, entry.link?.let(WebAddress::host).orEmpty(),
                    whole.files, asked.request)
                id
            }
        } catch (problem: ReadingProblem) {
            if (saved == null && (problem.kind == ReadingProblem.Kind.UNREACHABLE ||
                    problem.isRefusal(409) || problem.isRefusal(413) || problem.isRefusal(429))) {
                withContext(session.background) { receipt(id).delete() }
                refreshRows()
            }
            throw problem
        }
        record(id, asked.copy(receipt = result))
        refreshRows()
        result
    }

    companion object {
        // A lost first reply may already have a receipt. Only some repeat refusals rule that out.
        internal fun wasNotStored(error: ReadingProblem, first: Boolean) = when (error.kind) {
            ReadingProblem.Kind.UNREACHABLE, ReadingProblem.Kind.CERTIFICATE -> first
            ReadingProblem.Kind.REFUSED -> if (first) error.status < 500 || error.status == 503 else when (error.status) {
                429 -> error.reason == "quota_exhausted"
                409 -> error.reason == "terms_changed"
                else -> error.status == 413
            }
            else -> false
        }

        internal fun refusal(error: ReadingProblem) = when {
            error.isRefusal(403) -> "当前身份不能提交资料，没有提交。"
            error.isRefusal(413) && error.reason == "storage_limit" -> "你的存储空间已满，没有提交。请联系管理员提高上限。"
            error.isRefusal(413) -> "超过服务允许的大小，没有提交。"
            error.isRefusal(429) -> "提交次数或空间已用完，没有提交。"
            error.isRefusal(409) && error.reason in listOf("terms_changed", "episode_terms_changed") -> "处理条件变了，没有提交。请重新核对。"
            error.isRefusal(503) -> "服务没有开启节目处理，没有提交。"
            error.kind == ReadingProblem.Kind.UNREACHABLE -> "连不上服务，没有提交。内容还在这台设备上。"
            else -> "没有提交。" + MobileSession.message(error)
        }
    }
}
