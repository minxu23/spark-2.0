package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.serialization.Required
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import dev.sparkcloud.spark2.core.BatchOutbox.Destination.mac
import dev.sparkcloud.spark2.core.BatchOutbox.Entry.State as BatchState

@Serializable
data class MacBatches(
    @Required val outbox: BatchOutbox = BatchOutbox(),
    val seen: BatchTask.Conditions? = null, val seenFrom: String? = null,
    val replaced: Set<String>? = null, val finished: Set<String>? = null, val problem: String? = null,
)

private val MacSync.batchFile get() = File(folder, "batches.json")
private val SavedDevice.peer get() = route.certificate.orEmpty() + ":" + fingerprint(token.toByteArray()).take(16)
private const val TOO_OLD = "Mac 上的 Spark 版本较旧，还不能接任务。更新后会自动交过去。"
private val ReadingProblem.tooOld get() = isRefusal(404) && reason == "unknown_operation"

internal fun MacSync.loadBatches(): Boolean {
    if (isBatchListLoaded) return true
    val bytes = try { batchFile.contents() } catch (_: IOException) { return false }
    if (bytes != null) _batches.value = decodeOrNull<MacBatches>(String(bytes)) ?: return false
    isBatchListLoaded = true
    return true
}

private fun MacSync.keep(next: MacBatches) {
    try {
        folder.makeFolder()
        batchFile.replace(MacShare.format.encodeToString(next).toByteArray())
    } catch (_: IOException) {
        throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.DISK)
    }
    _batches.value = next
}

private fun MacSync.editBatch(edit: BatchOutbox.() -> Unit) {
    val current = batches.value
    keep(current.copy(outbox = current.outbox.copy().apply(edit)))
}

data class MacBatchConditions(val conditions: BatchTask.Conditions, val isCurrent: Boolean)

suspend fun MacSync.batchConditions(): MacBatchConditions? {
    val saved = device.load() ?: return null
    if (!isPaired || !loadBatches()) return null
    val client = MacClient(saved.route, saved.token, transport)
    val now = try { client.call<BatchTask.Conditions>(MacShare.TASK_CONDITIONS) }
    catch (error: ReadingProblem) {
        if (error.tooOld) _batches.value = batches.value.copy(problem = TOO_OLD)
        return batches.value.takeIf { it.seenFrom == saved.peer }?.seen?.let { MacBatchConditions(it, false) }
    }
    try { keep(batches.value.copy(seen = now, seenFrom = saved.peer, problem = null)) } catch (_: LocalLibrary.Problem) {}
    return MacBatchConditions(now, true)
}

fun MacSync.handToMac(items: List<BatchTask.Item>, action: BatchTask.Action, seeing: BatchTask.Conditions?,
                      articles: List<String> = emptyList(), at: Long = session.now()) {
    val peer = device.load()?.peer
    if (!isPaired || peer == null || !loadBatches()) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.DISK)
    val next = batches.value
    val outbox = next.outbox.copy()
    for (part in items.filter { it.isValid }.distinctBy { it.id }.chunked(BatchTask.most)) {
        val request = UUID.randomUUID().toString().uppercase()
        val submit = BatchTask.Submit(request, action, seeing ?: BatchTask.Conditions("", "", ""), part)
        outbox.add(submit, mac, peer, at - 978307200.0)
        if (seeing == null) outbox.refused(request, "还没有看过 Mac 用哪个模型，连上后请确认一次。")
    }
    keep(next.copy(outbox = outbox, replaced = if (articles.isEmpty()) next.replaced else next.replaced.orEmpty() + articles))
}

internal fun LocalLibrary.Entry.sameSound(other: LocalLibrary.Entry): Boolean {
    if (!other.audio.isNullOrEmpty()) return audio == other.audio
    return published != null && other.published != null && title == other.title && source == other.source &&
        published / 86400 == other.published / 86400
}

internal suspend fun MacSync.supersede() {
    val replaced = batches.value.replaced?.takeIf { it.isNotEmpty() } ?: return
    val store = session.openLibrary()?.store ?: return
    if (!store.isReadable()) return
    val states = store.states()
    val all = library.all()
    val services = library.heldByServices()
    val remove = mutableSetOf<String>()
    for (id in replaced) {
        val old = all.firstOrNull { it.id == id }
        if (old == null || old.archived || MacSync.isTouched(old, states[id]) || id in contents.pairs) {
            remove += id
            continue
        }
        if (session.librarySync.value?.holds(id) == true || services == null || id in services.held || id in services.sending) continue
        val item = old.batchItem(session.subscriptions?.state?.value?.feeds.orEmpty())
        if (!item.isValid || item.id !in batches.value.finished.orEmpty()) continue
        val video = item.video
        if (all.none { other ->
            other.id != id && !other.archived && other.origin == LocalLibrary.MAC &&
                (old.audio == null && old.link != null && other.link == old.link ||
                 video != null && (other.video ?: other.link?.let(WebAddress::video)) == video ||
                 old.audio != null && video == null && old.sameSound(other))
        }) continue
        library.setArchived(id, true)
        remove += id
    }
    if (remove.isNotEmpty()) keep(batches.value.copy(replaced = batches.value.replaced?.minus(remove)))
}

fun MacSync.confirmBatch(id: String, seeing: BatchTask.Conditions) {
    val peer = device.load()?.peer ?: return
    if (loadBatches()) editBatch { confirm(id, peer, seeing, UUID.randomUUID().toString().uppercase()) }
}

fun MacSync.removeBatch(id: String) {
    if (!loadBatches()) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.DISK)
    val entry = batches.value.outbox.entries.firstOrNull { it.id == id } ?: return
    editBatch { if (entry.state == BatchState.done || entry.stopping == true || !isPaired) remove(id) else stop(id) }
}

fun MacSync.retryBatch(id: String) {
    if (!loadBatches()) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.DISK)
    editBatch { retry(id) }
}

private fun MacSync.took(progress: List<BatchTask.Progress>, asked: List<String> = emptyList()) {
    val current = batches.value
    val done = progress.flatMap { it.finished.orEmpty() }
    val finished = if (!current.replaced.isNullOrEmpty() && done.isNotEmpty()) current.finished.orEmpty() + done else current.finished
    keep(current.copy(outbox = current.outbox.copy().apply { take(progress, asked) }, finished = finished))
}

internal suspend fun MacSync.handOver(client: MacClient) {
    val peer = device.load()?.peer ?: return
    if (!loadBatches()) return
    val outbox = batches.value.outbox.copy()
    outbox.lose(mac, peer)
    if (outbox != batches.value.outbox) keep(batches.value.copy(outbox = outbox))
    val stop = outbox.toStop()
    if (stop.isEmpty() && outbox.entries.none {
        it.destination == mac && (it.state == BatchState.queued || it.state == BatchState.sent || it.retrying == true)
    }) return
    try {
        if (stop.isNotEmpty()) {
            client.call<BatchTask.Status>(MacShare.TASK_CANCEL, payload(BatchTask.Ask(stop)))
            editBatch { stopped(stop) }
        }
        val retry = batches.value.outbox.toRetry(mac, peer)
        if (retry.isNotEmpty()) {
            val reply = client.call<BatchTask.Status>(MacShare.TASK_RETRY, payload(BatchTask.Ask(retry)))
            took(reply.tasks, retry)
        }
        val now = client.call<BatchTask.Conditions>(MacShare.TASK_CONDITIONS)
        val next = batches.value.copy(outbox = batches.value.outbox.copy(), seen = now, seenFrom = peer, problem = null)
        val due = next.outbox.due(mac, peer, now)
        keep(next)
        for (submit in due) {
            if (batches.value.outbox.entries.none { it.id == submit.request && it.state == BatchState.queued && it.stopping != true }) continue
            val progress = try { client.call<BatchTask.Progress>(MacShare.TASK_SUBMIT, payload(submit)) }
            catch (error: ReadingProblem) {
                val words = when {
                    error.isRefusal(400) -> "Mac 没有接这批任务。请移除后重新选。"
                    error.isRefusal(409) -> "Mac 上的模型或资料库变了，请核对后重新交。"
                    else -> throw error
                }
                editBatch { refused(submit.request, words) }
                continue
            }
            editBatch { sent(submit.request) }
            took(listOf(progress))
        }
        val open = batches.value.outbox.open(mac, peer)
        if (open.isNotEmpty()) {
            val status = client.call<BatchTask.Status>(MacShare.TASK_STATUS, payload(BatchTask.Ask(open)))
            took(status.tasks, open)
        }
    } catch (error: ReadingProblem) {
        val current = batches.value
        when {
            error.tooOld -> keep(current.copy(outbox = current.outbox.copy().apply { stopped(toStop()) }, problem = TOO_OLD))
            error.isRefusal(503) && error.reason == "tasks_unavailable" -> _batches.value = current.copy(problem = "Mac 现在不能接任务，稍后会再试。")
            error.isRefusal(503) && error.reason == "tasks_full" -> _batches.value = current.copy(problem = "Mac 上排队的任务太多，稍后会再试。")
            else -> throw error
        }
    }
}
