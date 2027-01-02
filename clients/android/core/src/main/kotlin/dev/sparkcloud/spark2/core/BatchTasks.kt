package dev.sparkcloud.spark2.core

import kotlinx.serialization.Required
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

object BatchLimit {
    // Foldables use phone, even when open.
    enum class Device { phone, pad }
    fun own(device: Device) = if (device == Device.pad) 30 else 10
    fun isLarge(count: Int, device: Device) = count > own(device)
    internal fun message(device: Device) = "一次超过${own(device)}篇，这台设备不自己做。请在书架里选中这些文章，交给电脑处理。"
}

object BatchTask {
    const val most = 500
    internal val kinds = setOf("播客", "信息", "会议", "剪藏", "论文")
    private val videoName = Regex("[A-Za-z0-9_-]{11}")
    private val soundMark = Regex("[0-9a-f]{64}")
    internal val uuid = Regex("[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")

    @Serializable enum class Action { collect, process }
    @Serializable data class Conditions(val library: String, val episodeModel: String, val articleModel: String) {
        val canSummarize get() = episodeModel.isNotEmpty() && articleModel.isNotEmpty()
    }

    @Serializable data class Item(
        val link: String, val title: String, val kind: String, val source: String,
        val published: Long? = null, val video: String? = null, val audio: String? = null, val feed: String? = null,
        @Required val id: String = Item.id(link, video, audio),
    ) {
        companion object {
            fun id(link: String, video: String?, audio: String? = null) =
                video?.let { "v:$it" } ?: fingerprint((audio ?: link).toByteArray()).take(32)
            fun mark(address: String) = fingerprint(address.toByteArray())
        }

        @Transient val isValid = (audio == null) == (feed == null) && (audio == null || soundMark.matches(audio)) &&
            kind in kinds && (video == null || videoName.matches(video)) && setOfNotNull(link, feed).all { address ->
                val url = address.toHttpUrlOrNull()
                url != null && address.startsWith(url.scheme + "://", ignoreCase = true) && !PrivateAddress.forBatch(address, url)
            }
    }

    @Serializable data class Submit(val request: String, val action: Action, val conditions: Conditions, val items: List<Item>) {
        val isValid get() = uuid.matches(request) && items.size in 1..most && items.all { it.isValid } &&
            items.map { it.id }.toSet().size == items.size && (action == Action.collect || conditions.canSummarize)
    }

    @Serializable data class Ask(val requests: List<String>)
    @Serializable data class Progress(
        val request: String, val waiting: Int, val done: Int, val failed: Int, val note: String? = null,
        @Required val isHeld: Boolean = false, val finished: List<String>? = null, val isCancelled: Boolean? = null,
    ) {
        val isOver get() = waiting == 0 && !isHeld
    }
    @Serializable data class Status(val tasks: List<Progress>)
}

@Serializable
data class BatchOutbox(@Required var entries: List<Entry> = emptyList(), var dropped: List<String>? = null) {
    @Serializable enum class Destination { mac, team, cloud }
    @Serializable data class Entry(
        val submit: BatchTask.Submit, val destination: Destination, val peer: String,
        val state: State, val note: String? = null, val done: Int, val failed: Int,
        /** Seconds since 2001-01-01, as encoded by Foundation. */
        val created: Double, val stopping: Boolean? = null, val retrying: Boolean? = null,
    ) {
        @Serializable enum class State { queued, sent, held, done }
        val id get() = submit.request
        fun held(words: String) = copy(state = State.held, note = words, retrying = null)
    }

    fun add(submit: BatchTask.Submit, destination: Destination, peer: String, at: Double) {
        if (entries.any { it.id == submit.request }) return
        entries += Entry(submit, destination, peer, Entry.State.queued, done = 0, failed = 0, created = at)
        while (entries.size > 50) remove(entries.firstOrNull { it.state == Entry.State.done }?.id ?: break)
    }

    fun due(destination: Destination, peer: String, conditions: BatchTask.Conditions): List<BatchTask.Submit> {
        val due = mutableListOf<BatchTask.Submit>()
        entries = entries.map {
            when {
                it.destination != destination || it.state != Entry.State.queued || it.stopping == true -> it
                it.peer != peer -> it.held("配对的电脑或资料库换了，请核对后重新交。")
                it.submit.conditions != conditions -> it.held("处理用的模型或资料库变了，请核对后重新交。")
                else -> {
                    due += it.submit
                    it
                }
            }
        }
        return due
    }

    private fun change(id: String, edit: (Entry) -> Entry) { entries = entries.map { if (it.id == id) edit(it) else it } }
    fun retry(id: String) = change(id) { if (it.failed > 0 && it.state == Entry.State.done) it.copy(retrying = true) else it }
    fun toRetry(destination: Destination, peer: String) = entries.filter {
        it.destination == destination && it.peer == peer && it.retrying == true && it.state == Entry.State.done
    }.map { it.id }
    fun sent(id: String) = change(id) { it.copy(state = Entry.State.sent, note = null) }
    fun refused(id: String, note: String) = change(id) { it.held(note) }
    fun open(destination: Destination, peer: String) = entries.filter {
        it.destination == destination && it.peer == peer && it.state == Entry.State.sent
    }.map { it.id }

    fun lose(destination: Destination, peer: String) {
        entries = entries.map {
            if (it.destination == destination && it.peer != peer && it.state == Entry.State.sent) {
                dropped = dropped.orEmpty() + it.id
                it.held("配对的电脑或资料库换了，这批的进度看不到了。请核对后重新交，或移除。")
            } else it
        }
    }

    fun stop(id: String) = change(id) { it.copy(stopping = true, note = null, retrying = null) }
    fun toStop() = entries.filter { it.stopping == true }.map { it.id } + dropped.orEmpty()
    fun stopped(requests: List<String>) {
        entries = entries.filterNot { it.stopping == true && it.id in requests }
        dropped = dropped?.minus(requests.toSet())
    }

    fun take(progress: List<BatchTask.Progress>, asked: List<String> = emptyList()) {
        for (id in asked) if (progress.none { it.request == id }) refused(id, "Mac 上没有这批任务的记录，请核对后重新交。")
        for (one in progress) change(one.request) {
            it.copy(retrying = null, done = one.done, failed = one.failed,
                state = when { one.isHeld -> Entry.State.held; one.isOver -> Entry.State.done; else -> Entry.State.sent },
                note = if (one.isCancelled == true) "已停止，完成的部分保留。" else one.note)
        }
    }

    fun confirm(id: String, peer: String, conditions: BatchTask.Conditions, newRequest: String) = change(id) {
        if (id !in dropped.orEmpty()) dropped = dropped.orEmpty() + id
        it.copy(submit = it.submit.copy(request = newRequest, conditions = conditions), peer = peer,
            state = Entry.State.queued, note = null, retrying = null)
    }

    fun remove(id: String) { entries = entries.filterNot { it.id == id } }
}
