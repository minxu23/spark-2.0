package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ServiceOutbox.State
import dev.sparkcloud.spark2.core.ServiceOutbox.Terms
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Required
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

@Serializable
data class ServiceOutbox(@Required var items: List<Item> = emptyList(), @Required var seen: Map<String, Terms> = emptyMap()) {
    @Serializable data class Owner(val account: String, val place: String) {
        val key get() = "$account\n$place"
    }

    @Serializable data class Terms(val paid: Boolean, val model: String? = null, @Required val summarizes: Boolean = true) {
        companion object {
            fun from(offer: Inbox.EpisodeOffer, ownModels: Boolean) = if (!offer.acceptableTerms) null
                else Terms(offer.paidModel, offer.ownModel, offer.paidModel || !ownModels)
        }
    }

    @Serializable enum class State { queued, asked, sent, held, failed }
    @Serializable data class Item(
        val id: String, val video: String, val title: String, val action: BatchTask.Action, val owner: Owner,
        val terms: Terms? = null, val state: State, val task: String? = null, val note: String? = null,
    )

    fun items(owner: Owner) = items.filter { it.owner == owner }
    fun due(owner: Owner) = items(owner).filter { it.state == State.queued || it.state == State.asked }
    fun terms(owner: Owner) = seen[owner.key]

    internal fun add(chosen: List<BatchTask.Item>, action: BatchTask.Action, owner: Owner, agreed: Terms?): Int {
        val known = items(owner).filterNot {
            it.state == State.failed || action == BatchTask.Action.process && it.action == BatchTask.Action.collect && it.state == State.queued
        }.mapTo(mutableSetOf()) { it.video }
        val added = chosen.mapNotNull {
            val video = it.video ?: return@mapNotNull null
            if (!it.isValid || !known.add(video)) return@mapNotNull null
            Item("phone-" + UUID.randomUUID(), video, it.title, action, owner, agreed, State.queued)
        }
        val replaced = added.mapTo(mutableSetOf()) { it.video }
        val next = items.filterNot { it.owner == owner && it.video in replaced } + added
        var spare = next.count { it.state == State.sent } - 1000
        items = next.filterNot { it.state == State.sent && spare-- > 0 }
        return added.size
    }

    internal fun update(item: Item) { items = items.map { if (it.id == item.id) item else it } }

    internal fun hold(owner: Owner, current: Terms) {
        items = items.map {
            if (it.owner == owner && it.state == State.queued && it.terms != current)
                it.copy(state = State.held, note = if (it.terms == null) "排队时还没看到处理条件，请确认一次。" else "处理条件变了，请重新确认。")
            else it
        }
    }

    internal fun confirm(owner: Owner, agreed: Terms) {
        items = items.map {
            if (it.owner == owner && it.state == State.held && (agreed.summarizes || it.action == BatchTask.Action.collect))
                it.copy(terms = agreed, state = State.queued, note = null)
            else it
        }
    }
}

val Connection.canSubmitEpisodes get() = !ended && !isLocal && service in listOf(ServiceMode.TEAM, ServiceMode.CLOUD) &&
    info.paired && info.mayWrite && (info.deletionState == null || info.deletionState == "active") && info.episode && info.taskExecution

class ServiceBatches(folder: File?) {
    companion object {
        fun owner(connection: Connection) = ServiceOutbox.Owner(connection.store.identity.file, connection.route.place)
    }

    data class Conditions(val terms: Terms?, val remaining: Int?, val isCurrent: Boolean, val problem: String? = null)
    data class Snapshot(val outbox: ServiceOutbox = ServiceOutbox(), val problem: String? = null, val isSending: Boolean = false)
    private val current = MutableStateFlow(Snapshot())
    val state = current.asStateFlow()
    val outbox get() = current.value.outbox
    val problem get() = current.value.problem
    val isSending get() = current.value.isSending
    private val file = folder?.let { File(it, "service-batches.json") }
    private var readable = true

    init {
        try {
            val bytes = file?.contents()
            if (bytes != null) current.value = Snapshot(decodeOrNull<ServiceOutbox>(String(bytes)) ?: throw IOException())
        } catch (_: IOException) {
            readable = false
            current.value = Snapshot(problem = "读不出之前排队的批量任务，文件原样保留。")
        }
    }

    private fun <T> change(edit: ServiceOutbox.() -> T): T {
        if (!readable) throw IOException("读不出之前排队的批量任务，文件原样保留。")
        val next = outbox.copy()
        val result = next.edit()
        if (file != null) {
            file.parentFile!!.makeFolder()
            file.replace(MacShare.format.encodeToString(next).toByteArray())
        }
        current.value = current.value.copy(outbox = next)
        return result
    }

    suspend fun conditions(connection: Connection, video: String): Conditions {
        val owner = owner(connection)
        val offer = try { connection.writer.episodeOffer(video) } catch (error: ReadingProblem) {
            connection.session.check(error, connection)
            return Conditions(outbox.terms(owner), null, false)
        }
        val terms = Terms.from(offer, connection.info.articleEdition == true)
            ?: return Conditions(null, null, true, "这台服务的处理条件，手机上不能确认。")
        try { change { seen = seen + (owner.key to terms) } } catch (_: IOException) {}
        return Conditions(terms, offer.remaining, true)
    }

    fun add(items: List<BatchTask.Item>, action: BatchTask.Action, connection: Connection, agreed: Terms?): Int =
        change { add(items, action, owner(connection), agreed) }

    fun confirm(connection: Connection, agreed: Terms) { change { confirm(owner(connection), agreed) } }

    fun remove(connection: Connection, states: Set<State>) {
        if (isSending) return
        val owner = owner(connection)
        change { items = items.filterNot { it.owner == owner && it.state in states } }
    }

    fun remove(id: String) {
        if (!isSending) change { items = items.filterNot { it.id == id } }
    }

    suspend fun run(connection: Connection) {
        if (isSending || !connection.canSubmitEpisodes) return
        val owner = owner(connection)
        val first = outbox.due(owner).firstOrNull() ?: return
        current.value = current.value.copy(isSending = true, problem = null)
        try {
            val now = conditions(connection, first.video)
            if (!now.isCurrent || now.terms == null) {
                current.value = current.value.copy(problem = now.problem)
                return
            }
            val tried = mutableSetOf<String>()
            var broken = 0
            while (!connection.ended) {
                change { hold(owner, now.terms) }
                val due = outbox.due(owner).filterNot { it.id in tried }
                val item = due.firstOrNull { it.note == null } ?: due.firstOrNull() ?: return
                tried += item.id
                // The name and the uncertain state must survive even if no answer arrives.
                val asked = item.copy(state = State.asked)
                change { update(asked) }
                try {
                    val model = if (item.action == BatchTask.Action.process) item.terms?.model else null
                    val task = connection.writer.submitEpisode(item.id, item.video, model)
                    broken = 0
                    change { update(asked.copy(state = State.sent, task = task, note = null)) }
                } catch (error: ReadingProblem) {
                    val stop = note(error, asked, item.state == State.queued)
                    if (error.kind == ReadingProblem.Kind.REFUSED && error.status >= 500) broken++
                    connection.session.check(error, connection)
                    if (stop || broken >= 3) return
                }
            }
        } catch (_: IOException) {
            current.value = current.value.copy(problem = "没有存下排队的任务，请检查储存空间。")
        } finally {
            current.value = current.value.copy(isSending = false)
        }
    }

    private fun note(error: ReadingProblem, item: ServiceOutbox.Item, first: Boolean): Boolean {
        if (!Inbox.wasNotStored(error, first)) {
            if (error.isRefusal(400, 500, 502)) {
                change { update(item.copy(note = "服务返回错误（${error.status}），可能已经收下。下次再核对。")) }
                return false
            }
            current.value = current.value.copy(problem = "没有收到答复，可能已经提交。下次用同一个请求核对，不会重复。")
            return true
        }
        val words = Inbox.refusal(error)
        when {
            error.isRefusal(409) && error.reason in listOf("terms_changed", "episode_terms_changed") ->
                change { update(item.copy(state = State.held, note = words)) }
            error.kind == ReadingProblem.Kind.REFUSED && !error.isRefusal(403, 404, 413, 429, 503) -> {
                change { update(item.copy(state = State.failed, note = words)) }
                return false
            }
            else -> change { update(item.copy(state = State.queued)) }
        }
        current.value = current.value.copy(problem = words)
        return true
    }
}
