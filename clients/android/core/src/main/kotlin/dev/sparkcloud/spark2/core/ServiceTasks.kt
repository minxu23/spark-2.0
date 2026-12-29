package dev.sparkcloud.spark2.core

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable

@Serializable
data class EpisodeTerms(val paidModel: Boolean, val provider: String? = null, val payer: String? = null, val model: String? = null)

enum class JobAction(val title: String) { PAUSE("暂停"), RESUME("继续"), CANCEL("取消任务"), RETRY("重试") }

@Serializable
data class ServiceJob(val id: String, val state: String, val stage: String, val created: Long,
                      val title: String? = null, val video: String? = null, val updated: Long? = null,
                      val execution: Execution? = null, val canSummarize: Boolean = false, val revision: Int = 1) {
    @Serializable data class Execution(val waitReason: String, val actions: List<String>)
    val name get() = title?.takeIf { it.isNotBlank() } ?: video ?: "节目"
    val active get() = state in setOf("queued", "running", "pausing", "paused", "cancelling")
    val readable get() = state == "done" && execution?.actions?.contains("reader") == true
    val label get() = when (state) {
        "queued" -> if (execution?.waitReason == "worker_disabled") "排队中，服务尚未开启处理" else "排队中"
        "running" -> when (execution?.waitReason) {
            "captions_pending" -> "字幕生成中"
            "youtube_limited" -> "视频站点暂时限流"
            else -> if (stage == "summarize") "正在写小结" else "正在取得文稿"
        }
        "pausing" -> "正在暂停"
        "paused" -> "已暂停"
        "cancelling" -> "正在取消"
        "cancelled" -> "已取消"
        "done" -> if (execution?.waitReason == "captions_incomplete") "已完成，文稿不完整" else "已完成"
        "failed" -> when (execution?.waitReason) {
            "quota_exhausted" -> "失败，今天的次数已用完"
            "no_captions" -> "失败，未找到字幕"
            "captions_pending" -> "字幕生成中，稍后再试"
            "youtube_limited" -> "视频站点暂时限流"
            "captions_incomplete" -> "现有文稿不完整"
            "model_unavailable" -> "模型不可用，文稿已保留"
            else -> "处理失败"
        }
        else -> "未知状态"
    }
    fun actions(): List<JobAction> {
        val allowed = execution?.actions ?: return emptyList()
        return JobAction.entries.filter { action ->
            (action.name.lowercase() in allowed || action == JobAction.RETRY && state == "done" && canSummarize) && when (action) {
                JobAction.PAUSE -> state == "queued" || state == "running" && stage == "collect"
                JobAction.RESUME -> state == "paused"
                JobAction.RETRY -> state in setOf("failed", "cancelled") || state == "done" && canSummarize
                JobAction.CANCEL -> active && state != "cancelling"
            }
        }
    }
}

class ServiceTasks internal constructor(private val connection: Connection) {
    val available get() = !connection.ended && !connection.isLocal && connection.info.paired && connection.info.taskExecution && connection.info.mayWrite
    val list = Remote(connection) { it.jobs() }
    data class Offer(val task: ServiceJob, val model: String, val provider: String?)
    data class State(val working: Boolean = false, val offer: Offer? = null, val problem: String? = null)
    private var screen = 0L
    private val current = MutableStateFlow(State())
    val state = current.asStateFlow()
    fun dismiss() { screen++; if (!current.value.working) current.value = State() }

    fun request(task: ServiceJob, action: JobAction, confirmation: Offer? = null) {
        if (!available || current.value.working || action !in task.actions()) return
        if (confirmation !== current.value.offer || confirmation != null && (confirmation.task != task || action != JobAction.RETRY)) return
        val shown = list.state.value
        if (shown.loading || shown.problem != null || shown.value?.contains(task) != true) {
            current.value = State(problem = "任务已变化，请先刷新。")
            return
        }
        val origin = screen
        current.value = State(working = true)
        connection.session.scope.launch {
            var result = State()
            try {
                val answer = if (action == JobAction.RETRY) connection.client.capabilities() else null
                val terms = answer?.episodeTerms
                if (!available) return@launch
                if (answer != null && (!answer.mayWrite || !answer.taskExecution || !answer.paired || answer.member != connection.info.member ||
                        answer.service != connection.info.service || answer.workspace != connection.info.workspace || terms == null || terms.paidModel && (terms.payer != "member" || terms.model.isNullOrBlank()))) {
                    result = State(problem = "无法确认任务的处理条件，未提交。")
                    return@launch
                }
                val model = terms?.takeIf { it.paidModel }?.model
                if (model != null && confirmation == null) {
                    result = State(offer = Offer(task, model, terms.provider))
                    return@launch
                }
                if (list.state.value.problem != null || list.state.value.loading || confirmation?.model != model || confirmation != null && confirmation.provider != terms?.provider || list.state.value.value?.contains(task) != true) {
                    result = State(problem = "任务或模型已变化，请重新确认。")
                    return@launch
                }
                connection.writer.act(task.id, action, model)
            } catch (failure: ReadingProblem) {
                connection.session.check(failure, connection)
                result = State(problem = when {
                    failure.isLost -> "没有收到答复，请先核对最新状态。"
                    failure.isRefusal(409) -> "任务状态或模型已变化，请重新确认。"
                    failure.isRefusal(429) -> "今天的提交次数已用完。"
                    else -> MobileSession.message(failure)
                })
            } finally {
                if (available && result.offer == null) list.load()
                if (action == JobAction.CANCEL && result.problem == null && list.state.value.value?.any { it.id == task.id && it.state in setOf("done","failed") } == true)
                    result = State(problem = "任务刚刚已结束，没有取消。")
                current.value = if (origin != screen && result.offer != null) State() else result
            }
        }
    }
}
