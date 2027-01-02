package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Main-thread state for one paired service. Writes live with the session, even after the page closes. */
class CloudResearch internal constructor(
    private val reader: ReadingClient, private val writer: WritingClient, private val scope: CoroutineScope,
    isPhone: Boolean, private val now: () -> Long,
) {
    data class State(
        val isPhone: Boolean, val capability: CloudResearchCapability? = null, val entry: CloudResearchEntry? = null,
        val tasks: List<CloudResearchTask>? = null, val loading: Boolean = false, val problem: String? = null,
        val stopping: Set<String> = emptySet(), val kind: ResearchTask.Kind = ResearchTask.Kind.topic,
        val question: String = "", val picked: List<ShelfItem> = emptyList(), val offer: CloudResearchOffer? = null,
        val busy: Boolean = false, val note: String? = null, val uncertain: ResearchTask? = null,
    ) {
        val canTrack get() = capability != null && capability.version >= 2 && capability.tracking == true
        val canBegin get() = entry == CloudResearchEntry.ready || canTrack
        val hasSmallModel get() = !capability?.trackingModel.isNullOrEmpty()
        val most get() = minOf(capability?.materials ?: 50, if (isPhone) phoneMaterials else Int.MAX_VALUE)
        val isWatching get() = tasks?.any { it.isOpen && it.kind == ResearchTask.Kind.topic } == true
        fun has(item: ShelfItem) = picked.any { it.kind == item.kind && it.id == item.id }
        val tooMany get() = if (isPhone && (capability?.materials ?: 50) > phoneMaterials)
            "手机上一次最多选${most}篇。资料更多时，请用iPad或Mac发起。" else "一次最多选${most}篇。"

        internal val asked get() = question.trim()
        val names get() = asked.split('\n', '，', ',', '、', '；', ';').asSequence().map { it.trim() }
            .filter { it.codePointCount(0, it.length) in 2..60 }.distinct().take(20).toList()
        val canPrepare: Boolean get() {
            val text = asked
            if (busy || uncertain != null || text.isEmpty() || text.codePointCount(0, text.length) > 2000) return false
            return if (kind == ResearchTask.Kind.topic) entry == CloudResearchEntry.ready && picked.size in 1..most
                else canTrack && names.isNotEmpty()
        }
        val left: List<ShelfItem> get() {
            val usable = offer?.usable?.map { it.material } ?: return emptyList()
            return picked.filterNot { it.materialName in usable }
        }
    }

    private val mutable = MutableStateFlow(State(isPhone))
    val state = mutable.asStateFlow()
    private var current: State
        get() = mutable.value
        set(value) { mutable.value = value }
    private var identity: CloudResearchState? = null
    private var agreed: CloudResearchCapability.Model? = null
    private var again = false
    private var round = 0

    var isPhone: Boolean
        get() = current.isPhone
        set(value) { current = current.copy(isPhone = value) }
    var kind: ResearchTask.Kind
        get() = current.kind
        set(value) { if (value != kind) change(current.copy(kind = value)) }
    var question: String
        get() = current.question
        set(value) { if (value != question) change(current.copy(question = value)) }

    private fun change(draft: State) {
        round++
        current = draft.copy(offer = null, note = null)
    }

    fun toggle(item: ShelfItem): Boolean {
        val picked = current.picked.toMutableList()
        val index = picked.indexOfFirst { it.kind == item.kind && it.id == item.id }
        if (index >= 0) picked.removeAt(index) else {
            if (picked.size >= current.most) return false
            picked.add(item)
        }
        change(current.copy(picked = picked))
        return true
    }

    suspend fun shelf(query: String = "", after: String = "") = reader.researchShelf(query, after)

    suspend fun load() {
        if (current.loading) {
            again = true
            return
        }
        current = current.copy(loading = true)
        try {
            do {
                again = false
                try {
                    val info = reader.researchState()
                    identity = info
                    val entry = CloudResearchEntry.from(info.research)
                    current = current.copy(capability = info.research, entry = entry)
                    if (entry != CloudResearchEntry.ready && current.canTrack && current.uncertain == null && !current.busy)
                        kind = ResearchTask.Kind.tracking
                    if (entry !in listOf(CloudResearchEntry.old, CloudResearchEntry.role, CloudResearchEntry.account)) {
                        val listed = reader.researchTasks()
                        // A stop may have answered while the list was in flight.
                        val known = current.tasks.orEmpty().associate { it.id to it.progress }
                        current = current.copy(tasks = listed.map { row -> known[row.id]?.let(row::take) ?: row })
                    }
                    current = current.copy(problem = null)
                } catch (error: ReadingProblem) {
                    current = current.copy(problem = words(error))
                }
            } while (again)
        } finally {
            current = current.copy(loading = false)
        }
    }

    suspend fun stop(task: CloudResearchTask) = scope.async {
        if (task.id in current.stopping) return@async
        current = current.copy(stopping = current.stopping + task.id)
        try {
            val report = writer.stopResearch(task.id)
            current = current.copy(tasks = current.tasks?.map { if (it.id == task.id) it.take(report) else it }, problem = null)
        } catch (error: ReadingProblem) {
            current = current.copy(problem = "没有确认停止。" + words(error))
        } finally {
            current = current.copy(stopping = current.stopping - task.id)
        }
    }.await()

    suspend fun findings(id: String): CloudResearchFound {
        val items = mutableListOf<CloudResearchFound.Item>()
        var after = 0
        while (true) {
            val page = reader.researchFindings(id, after)
            items += page.items
            if (!page.hasMore || page.next <= after) return CloudResearchFound(items.reversed(), page.waiting, page.missed)
            after = page.next
        }
    }

    /** A changed quote needs a new confirmation. The daily balance alone does not. */
    private suspend fun quote(shown: CloudResearchOffer?): Boolean {
        val mine = round
        current = current.copy(busy = true, note = null)
        try {
            val found = reader.prepareResearch(current.picked.map { it.materialName }, current.asked)
            if (mine != round) return false
            if (shown != null && found.asksTheSameAs(shown)) return true
            val note = when {
                !found.canStart -> found.useless
                shown != null -> "资料、模型或费用刚刚有变化，请按下面的新内容再确认一次。"
                else -> null
            }
            current = current.copy(offer = found, note = note)
        } catch (error: ReadingProblem) {
            if (mine == round) current = current.copy(note = words(error))
        } finally {
            current = current.copy(busy = false)
        }
        return false
    }

    suspend fun prepare() {
        if (!current.canPrepare || kind != ResearchTask.Kind.topic) return
        current = current.copy(offer = null)
        quote(null)
    }

    suspend fun start(): Boolean = scope.async {
        val draft = current
        if (draft.busy) return@async false
        draft.uncertain?.let { return@async send(it, agreed) }
        if (!draft.canPrepare) return@async false
        val info = identity ?: return@async false
        val place = ResearchTask.Place.entries.firstOrNull { it.name == info.service } ?: return@async false
        val topic = draft.kind == ResearchTask.Kind.topic
        val until = now() + (if (topic) 30L else 365L) * 86_400
        val shown = if (topic) {
            val offer = draft.offer ?: return@async false
            if (!offer.canStart || !quote(offer)) return@async false
            offer
        } else null
        val task = ResearchTask(UUID.randomUUID().toString().uppercase(), draft.kind,
            if (topic) draft.asked else draft.names.joinToString("\n"), place,
            ResearchTask.Scope(info.workspace, info.member, shown?.usable.orEmpty()),
            ResearchTask.Consent(topic, shown?.most ?: 0L, until))
        send(task, shown?.model)
    }.await()

    private suspend fun send(task: ResearchTask, model: CloudResearchCapability.Model?): Boolean {
        current = current.copy(busy = true, note = null)
        fun uncertain(): State {
            agreed = model
            return current.copy(uncertain = task, note = "没有收到答复，不知道有没有开始。再试一次不会重复发起，也不会重复花钱。")
        }
        try {
            try {
                writer.startResearch(task, model)
            } catch (error: CancellationException) {
                current = uncertain()
                throw error
            } catch (error: ReadingProblem) {
                // The service looks up an existing UUID before these explicit rejections.
                current = when {
                    error.kind == Kind.REFUSED && (error.reason?.startsWith("research_") == true ||
                        error.reason in listOf("model_unavailable", "price_unknown")) ->
                        current.copy(uncertain = null, offer = null, note = words(error))
                    error.kind == Kind.UNREACHABLE || error.kind == Kind.CERTIFICATE ||
                        error.isExpiry || error.kind == Kind.REFUSED && error.status < 500 ->
                        current.copy(note = words(error))
                    else -> uncertain()
                }
                return false
            }
            change(current.copy(uncertain = null, question = "", picked = emptyList()))
            load()
            return true
        } finally {
            current = current.copy(busy = false)
        }
    }

    companion object {
        const val phoneMaterials = 10

        fun dollars(amount: Long): String {
            val cents = amount.coerceAtLeast(0) / 10_000 + if (amount % 10_000 > 0) 1 else 0
            val fraction = if (cents % 100 == 0L) "" else "." + (cents % 100).toString().padStart(2, '0')
            return "${cents / 100}${fraction}美元"
        }

        fun words(error: ReadingProblem): String = when (error.kind) {
            Kind.UNREACHABLE -> "连不上服务，请检查网络后重试。"
            Kind.LOST -> "没有收到完整答复，请重试。"
            Kind.CERTIFICATE, Kind.WRONG_SERVICE -> "服务与配对时不一致，已停止连接。"
            Kind.REFUSED -> when (error.reason) {
                ReadingProblem.EXPIRED -> "这台设备的授权已到期，请重新配对。"
                "research_disabled" -> CloudResearchEntry.off.words!!
                "model_unavailable" -> CloudResearchEntry.model.words!!
                "price_unknown" -> CloudResearchEntry.price.words!!
                "too_large" -> "所选资料太长，一次最多读40万字。请少选几篇。"
                "daily_limit" -> "每天的费用上限不够做这项研究。请换一个便宜些的模型，或请管理员调高上限。"
                "research_full" -> "进行中的研究已经有20项，请先停止一些再发起。"
                "research_material" -> "有资料刚刚改过或已移除，请重新核对。"
                "research_model" -> "你在服务上选的模型刚刚换过，这次没有开始。请重新核对费用。"
                "research_consent" -> "这次同意已过期，请重新核对后再发起。"
                "research_stranger" -> "账号或空间已变化，请重新打开这个页面。"
                "storage_limit" -> "你的存储空间已满，请联系管理员提高上限。"
                else -> when (error.status) {
                    404 -> "服务上找不到这一项，它可能已被移除，或服务还没有更新。"
                    401, 403 -> "没有权限，请重新连接这个服务。"
                    429 -> "请求太频繁，请稍后再试。"
                    in 500..Int.MAX_VALUE -> "服务暂时出错，请稍后重试。"
                    else -> unreadable
                }
            }
            else -> unreadable
        }

        private const val unreadable = "服务的答复无法读取，请更新Spark后重试。"
    }
}
