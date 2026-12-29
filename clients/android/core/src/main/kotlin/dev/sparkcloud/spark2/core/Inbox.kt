package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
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
                            val payer: String? = null, val model: String? = null) {
        val ownModel get() = model?.takeIf { paidModel && payer == "member" && it.isNotBlank() }
        val acceptable get() = result == "private" && !allowAudio && modelCost == 0L && audioUploadBytes == 0L &&
            remaining > 0 && (!paidModel || ownModel != null)
    }

    data class Row(val id: String, val title: String, val address: String?, val revision: Int,
                   val pending: Boolean, val sent: Boolean, val target: String?) {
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
        _rows.value = library.all().asReversed().filterNot { it.archived }.map {
            val sent = submission(it.id)
            Row(it.id, it.title, it.link, it.rev, sent != null && sent.receipt == null, sent?.receipt != null, sent?.target?.service)
        }
    }

    suspend fun collect(clip: Clip) = gate.withLock {
        val id = library.collect(clip)
        refreshRows()
        id
    }

    suspend fun draft(row: Row): Draft? = gate.withLock {
        library.whole(row.id)?.let { Draft(it.title, it.body, it.files) }
    }

    suspend fun edit(row: Row, title: String, body: String) = gate.withLock {
        require(title.isNotBlank() && body.isNotBlank())
        check(submission(row.id) == null)
        library.save(row.id, row.revision, title, body)
        refreshRows()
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
        val result = if (whole == null) connection.writer.submitEpisode(asked.request, checkNotNull(asked.episode))
        else {
            val label = if (entry.link == null) "随手记" else "剪藏"
            connection.writer.create(id, whole.title, whole.body, label, entry.link?.let(WebAddress::host).orEmpty(),
                whole.files, asked.request)
            id
        }
        record(id, asked.copy(receipt = result))
        refreshRows()
        result
    }
}
