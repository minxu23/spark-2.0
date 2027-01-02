package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable

@Serializable
data class CloudResearchCapability(
    val version: Int, val topic: Boolean? = null, val tracking: Boolean? = null, val reason: String? = null,
    val trackingModel: String? = null, val daily: Long? = null, val materials: Int? = null, val model: Model? = null,
) {
    @Serializable data class Model(val provider: String, val name: String)
}

@Serializable
internal data class CloudResearchState(val workspace: String, val member: String, val service: String, val research: CloudResearchCapability? = null)

enum class CloudResearchEntry(val words: String?) {
    old("这个服务还没有更新，暂时不能在上面做研究。请联系管理员更新服务。"),
    role("你在这个服务里是访客，只能查看与你共享的资料，不能发起研究。"),
    account("这个账号现在不能使用，不能发起研究。"),
    off("管理员还没有打开云端研究。需要时请联系管理员。"),
    model("你还没有在这个服务上选好模型。请先在网页版或Mac的“模型”里填写自己的模型服务，再回来发起专题研究。"),
    price("查不到你所选模型的价格，没法守住费用上限，所以不能发起专题研究。请换一个模型，或请管理员填写单价。"),
    other("这个服务暂时不能发起研究。请更新Spark后再看，或联系管理员。"),
    ready(null);

    companion object {
        internal fun from(capability: CloudResearchCapability?): CloudResearchEntry {
            if (capability == null || capability.version < 2) return old
            if (capability.topic == true && capability.reason.isNullOrEmpty()) return ready
            return listOf(role, account, off, model, price).firstOrNull { it.name == capability.reason } ?: other
        }
    }
}

@Serializable
data class CloudResearchTask(
    val kind: ResearchTask.Kind, val question: String, val materials: Int, val limit: Long,
    private val task: String, private val number: Int, private val state: ResearchProgress.State,
    private val done: Int, private val all: Int, private val spent: Long, private val at: Long,
    private val refusal: ResearchTask.Refusal? = null, private val result: String? = null,
) {
    val id get() = task
    val progress get() = ResearchProgress(task, number, state, done, all, spent, at, refusal, result)
    val isOpen get() = state in listOf(ResearchProgress.State.waiting, ResearchProgress.State.running, ResearchProgress.State.paused)
    val spending get() = (if (result == null && spent > 0) "已花和预留" else "已花") + CloudResearch.dollars(spent)

    internal fun take(report: ResearchProgress): CloudResearchTask =
        if (!report.follows(progress)) this else copy(number = report.number, state = report.state, done = report.done,
            all = report.all, spent = report.spent, at = report.at, refusal = report.refusal, result = report.result)

    val words: String get() = when (state) {
        ResearchProgress.State.waiting -> when {
            kind == ResearchTask.Kind.tracking -> if (done == 0) "正在跟踪，每天查看一次" else "正在跟踪，已查看${done}次"
            done == 0 -> "等待开始"
            else -> "等待继续，已完成$done/$all"
        }
        ResearchProgress.State.running -> if (all == 0) "正在研究" else "正在研究，已完成$done/$all"
        ResearchProgress.State.paused -> "已暂停"
        ResearchProgress.State.failed -> "没有完成，请重新发起"
        ResearchProgress.State.finished -> when {
            result != null -> "报告已写好"
            kind == ResearchTask.Kind.topic && all > 0 && done >= all -> "所选资料里没有与问题有关的内容"
            else -> "已停止"
        }
        ResearchProgress.State.refused -> when (refusal) {
            ResearchTask.Refusal.material -> "已停下：有资料改过、删除了，或不能用于研究"
            ResearchTask.Refusal.consent -> if (kind == ResearchTask.Kind.tracking) "已停下：跟踪已到期，请重新发起" else "已停下：费用到了上限、模型换过，或同意已过期"
            ResearchTask.Refusal.localOnly -> "已停下：有资料只能留在本机"
            ResearchTask.Refusal.stranger, null -> "已停下：账号不能再使用这个服务"
        }
    }
}

@Serializable
data class CloudResearchOffer(
    val materials: List<Item>, val most: Long, val parts: Int, val skipped: Int, val left: Long, val model: CloudResearchCapability.Model,
) {
    @Serializable data class Item(val material: String, val revision: String, val usable: Boolean)

    val usable get() = materials.filter { it.usable }.map { ResearchTask.Source(it.material, it.revision) }
    val canStart get() = most > 0 && materials.any { it.usable }
    val takesLonger get() = most > left
    internal fun asksTheSameAs(other: CloudResearchOffer) =
        materials == other.materials && most == other.most && skipped == other.skipped && model == other.model

    internal val useless get() = if (usable.isEmpty()) "所选资料都不能用于研究。可以用的是你自己的文章和节目，不包括别人共享的。"
        else "所选资料里没有可用的段落。单个段落超过1.2万字时用不上，请先给原文分段。"
}

@Serializable
internal data class CloudResearchFindings(val items: List<CloudResearchFound.Item>, val next: Int, val hasMore: Boolean, val waiting: Int, val missed: Int)

data class CloudResearchFound(val items: List<Item>, val waiting: Int, val missed: Int) {
    @Serializable
    data class Item(
        val sequence: Int, val material: String, val reason: String, val word: String,
        val title: String? = null, val at: Long, val related: Boolean? = null,
    ) {
        val id get() = sequence
        val target get() = when {
            reason == "removed" || material.isEmpty() -> null
            material.startsWith("job:") -> ShelfItem.Key(ResourceKind.JOB, material.drop(4))
            else -> ShelfItem.Key(ResourceKind.DOC, material)
        }
        val words get() = when (reason) {
            "added" -> when {
                word.isEmpty() -> "小模型认为有关"
                related == false -> "提到“$word”，小模型认为关系不大"
                else -> "提到“$word”"
            }
            "revised" -> "内容有更新"
            "removed" -> "已移除或不再共享"
            else -> "有变化"
        }
    }

    fun note(smallModel: Boolean): String? = buildString {
        if (!smallModel) append("只按名称查找，换了说法的资料可能会漏掉。")
        if (waiting > 0) append("还有${waiting}篇等小模型查看。")
        if (missed > 0) append("有${missed}篇小模型没有查成，可能有遗漏。")
    }.ifEmpty { null }
}

internal val ShelfItem.materialName get() = if (kind == ResourceKind.JOB) "job:$id" else id
