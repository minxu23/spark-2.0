package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** One opt-in shelf per installation, bound to one remembered device, service and account. */
class OfflineShelf internal constructor(private val parent: File?, private val now: () -> Long) {
    @Serializable data class Entry(val id: String, val title: String, val rev: Int, val saved: Long, val size: Int, val digest: String)
    @Serializable internal data class Index(val device: String, val info: Capabilities, val expires: Long, val entries: List<Entry> = emptyList())
    private var generation = 0L
    private val folder = parent?.let { File(it, "Offline") }
    private val indexFile = folder?.let { File(it, "index.json") }
    private var index: Index? = null
    private val rows = MutableStateFlow<List<Entry>>(emptyList())
    val entries = rows.asStateFlow()
    private val enabled = MutableStateFlow(false)
    val on = enabled.asStateFlow()
    private val warning = MutableStateFlow<String?>(null)
    val problem = warning.asStateFlow()

    private fun bind(token: String, route: ServiceRoute) = fingerprint((route.place + "\n" + token).toByteArray())
    private fun log(value: Index) {
        indexFile!!.replace(json.encodeToString(value).toByteArray())
        index = value
        rows.value = value.entries
        enabled.value = true
        warning.value = null
    }

    internal fun resume(device: SavedDevice): Index? {
        val value = try { indexFile?.contents()?.let { decodeOrNull<Index>(String(it)) } } catch (_: IOException) { null }
        if (value == null || value.entries.size > 200 || value.entries.distinctBy { it.id }.size != value.entries.size ||
            value.entries.any { it.id.isBlank() || it.size !in 1..LIMIT / 4 || !DIGEST.matches(it.digest) } ||
            value.entries.sumOf { it.size.toLong() } > LIMIT || value.info.member.isBlank() || !value.info.paired) {
            clear()
            return null
        }
        if (value.expires <= now() || !value.info.mayWrite || value.info.service != device.service.key ||
            value.device != bind(device.token, device.route) || device.earlier != null) { clear(); return null }
        index = value
        enabled.value = true
        rows.value = value.entries
        return value
    }

    internal fun attach(connection: Connection, remember: Boolean) {
        if (!remember || !connection.info.mayWrite) { clear(); return }
        val old = resume(SavedDevice(connection.service, connection.route, connection.token)) ?: return
        if (old.info.workspace != connection.info.workspace || old.info.member != connection.info.member) { clear(); return }
        try { log(old.copy(info = connection.info, expires = connection.expires)) } catch (_: IOException) { clear() }
    }

    fun turn(connection: Connection, active: Boolean) {
        if (connection.ended || connection.isLocal) return
        if (!active) { clear(); return }
        if (enabled.value || folder == null || !connection.session.remembers.value || !connection.info.mayWrite || connection.expires <= now()) return
        try {
            folder.makeFolder()
            log(Index(bind(connection.token, connection.route), connection.info, connection.expires))
        } catch (_: IOException) { warning.value = "无法保存离线设置，请检查存储空间。" }
    }

    internal fun clear() {
        generation++
        index = null
        enabled.value = false
        rows.value = emptyList()
        warning.value = if (folder?.exists() == true && !folder.deleteRecursively()) "离线文件未能全部删除，请检查存储空间。" else null
    }

    private fun forDevice(connection: Connection): Index? {
        val saved = index ?: return null
        if (connection.session.connection.value !== connection || !connection.session.remembers.value ||
            connection.ended || connection.isLocal || !connection.info.mayWrite ||
            saved.device != bind(connection.token, connection.route) || saved.info.workspace != connection.info.workspace ||
            saved.info.member != connection.info.member) return null
        return saved
    }

    fun available(connection: Connection): Boolean = forDevice(connection)?.let { it.expires > now() } == true

    private fun valid(connection: Connection): Index? {
        val saved = forDevice(connection) ?: return null
        if (saved.expires <= now()) { clear(); return null }
        return saved
    }

    private fun file(digest: String): File {
        require(DIGEST.matches(digest))
        return File(folder, digest)
    }

    internal suspend fun keep(connection: Connection, document: ReaderDocument) {
        if (document.kind != ResourceKind.DOC) return
        val before = valid(connection) ?: return
        if (document.owner != before.info.member || document.owner.isNullOrBlank()) { remove(document.id); return }
        val started = generation
        val (bytes, digest) = withContext(connection.session.background) {
            val bytes = json.encodeToString(document).toByteArray()
            bytes to fingerprint(bytes)
        }
        val current = valid(connection) ?: return
        if (started != generation || current.device != before.device || current.entries.any { it.id == document.id && it.rev > document.rev }) return
        if (bytes.size > LIMIT / 4) { remove(document.id); warning.value = "这篇文章超过15 MiB，未离线保存。"; return }
        val entry = Entry(document.id, document.title, document.rev, now(), bytes.size, digest)
        var size = 0L
        val kept = (listOf(entry) + current.entries.filterNot { it.id == entry.id }).take(200).takeWhile { size += it.size; size <= LIMIT }
        try {
            file(digest).replace(bytes)
            log(current.copy(entries = kept))
            val used = kept.mapTo(hashSetOf()) { it.digest }
            current.entries.filterNot { it.digest in used }.forEach { file(it.digest).delete() }
        } catch (_: IOException) {
            if (current.entries.none { it.digest == digest }) file(digest).delete()
            warning.value = "文章未能离线保存，请检查存储空间。"
        }
    }

    internal fun remove(id: String) {
        generation++
        val old = index ?: return
        val row = old.entries.firstOrNull { it.id == id } ?: return
        try {
            file(row.digest).delete()
            log(old.copy(entries = old.entries - row))
        } catch (_: IOException) { clear() }
    }

    internal suspend fun read(connection: Connection, key: ShelfItem.Key): ReaderDocument? {
        if (key.kind != ResourceKind.DOC) return null
        val current = valid(connection) ?: return null
        val row = current.entries.firstOrNull { it.id == key.id } ?: return null
        val doc = withContext(connection.session.background) {
            val data = try { file(row.digest).contents() } catch (_: IOException) { null }
            if (data != null && data.size == row.size && fingerprint(data) == row.digest) decodeOrNull<ReaderDocument>(String(data)) else null
        }
        if (valid(connection) !== current) return null
        if (doc == null || doc.id != key.id || doc.kind != key.kind || doc.rev != row.rev || doc.owner != current.info.member) {
            remove(row.id)
            return null
        }
        return doc
    }

    companion object {
        private const val LIMIT = 60 * 1024 * 1024
        private val DIGEST = Regex("[0-9a-f]{64}")
    }
}
