package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.Row
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import dev.sparkcloud.spark2.core.BatchOutbox.Entry.State as MacState
import dev.sparkcloud.spark2.core.ServiceOutbox.State as ServiceState
import java.io.IOException
import kotlinx.coroutines.launch

internal class BatchRequest(
    val found: BatchItems, val action: BatchTask.Action, val articles: List<String> = emptyList(),
    val handed: (String) -> Unit,
)

private const val noModel = "这台服务上还没有选整理模型，只能取文字稿。请先在网页版的模型设置里选好，再回来交。"
private const val notSaved = "没有存下，请检查储存空间后重试。"

@Composable
internal fun BatchHandoff(session: MobileSession, request: BatchRequest, close: () -> Unit) {
    val paired = session.mac?.state?.collectAsStateWithLifecycle()?.value
    val mac = session.mac?.takeIf { paired?.isPaired == true }
    val connection by session.connection.collectAsStateWithLifecycle()
    val service = connection?.takeIf { it.canSubmitEpisodes }
    val process = request.action == BatchTask.Action.process
    val (items, unable) = request.found
    val videos = remember(request) { items.filter { it.video != null } }
    var toService by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var seen by remember(mac) { mutableStateOf<MacBatchConditions?>(null) }
    var asking by remember(mac) { mutableStateOf(true) }
    var offer by remember(service) { mutableStateOf<ServiceBatches.Conditions?>(null) }
    val queue = session.serviceBatches
    LaunchedEffect(mac) {
        seen = mac?.batchConditions()
        asking = false
    }
    LaunchedEffect(service) {
        val first = videos.firstOrNull()?.video
        if (service != null && first != null) offer = queue.conditions(service, first)
    }
    Dialog(close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Sheet("交给别处处理", "取消", close) {
            Text("已选 ${items.size + unable} 项。一次超过 ${BatchLimit.own(session.batchDevice)} 项，这台设备不自己做。")
            if (unable > 0) Text("其中 ${unable} 项没有可以交出的网址，不包括在内。")
            if (mac != null && service != null) {
                Text("交给")
                Pills(listOf(false to "Mac", true to service.service.title), toService) { toService = it }
            }
            if (service != null && (toService || mac == null)) {
                val now = offer
                val terms = now?.terms
                Panel {
                    Fact("处理位置", service.service.title)
                    val left = items.size - videos.size
                    if (left > 0) Text("这台服务只接收 YouTube 视频。${left} 项文章或纯声音节目不会交出。")
                    if (videos.isNotEmpty() && now == null) CircularProgressIndicator()
                    if (now != null) {
                        if (terms != null) {
                            val model = terms.model
                            if (process && !terms.summarizes) Note(noModel)
                            else if (terms.paid && model != null) {
                                if (process) Fact("整理模型", model)
                                Meta(if (process) "翻译和小结用上面的模型，费用由模型服务商向你收取。" else "只收录文字稿，不调用你付费的模型。")
                            } else Meta("由这台服务按它自己的设置处理和整理，不另外产生模型费用。")
                        }
                        now.remaining?.let { if (it < videos.size) Note("现在还能提交 ${it} 次，其余在这台设备上排队。") }
                        val issue = now.problem
                        if (issue != null) Note(issue)
                        else if (!now.isCurrent) {
                            Meta(if (terms == null) "现在连不上服务，也还没看过处理条件。先存下，连上后请再确认一次。" else "现在连不上服务，以上是上次看到的。连上后条件一致才会自动交出。")
                        }
                    }
                }
                SaveButton(if (process) "交给服务收录并整理" else "交给服务收录",
                    videos.isNotEmpty() && now != null && (!now.isCurrent || terms != null) && !(process && terms?.summarizes == false)) {
                    val added = try { queue.add(videos, request.action, service, terms) }
                    catch (_: IOException) { problem = notSaved; return@SaveButton }
                    val skipped = videos.size - added
                    val note = if (skipped > 0) "${skipped} 项之前交过，没有重复交；缺小结的可以在任务中心补写。" else ""
                    request.handed(if (added == 0) note else "${added} 项已排队交给${service.service.title}，进度在「任务中心」。" + note)
                    session.work { queue.run(service) }
                    close()
                }
                Meta("只取字幕，不下载音频转写。进度和结果在「任务中心」里看。")
            } else if (mac != null) {
                val conditions = seen?.conditions
                Panel {
                    Fact("处理位置", "Mac「${paired?.name.orEmpty().ifEmpty { "我的 Mac" }}」")
                    if (process && conditions != null) {
                        if (conditions.canSummarize) {
                            Fact("节目整理模型", conditions.episodeModel)
                            Fact("文章整理模型", conditions.articleModel)
                            Meta("文字会发给上面的模型，云端模型可能产生费用。纯声音的节目只收录，不整理。")
                        } else Text("Mac 上还没有填写整理模型。请在 Mac 的「我的 → 助手与模型」填写后再交。")
                    }
                    if (asking) CircularProgressIndicator()
                    else if (seen?.isCurrent != true) Meta(mac.batches.value.problem ?:
                        if (seen == null) "现在连不上 Mac，也还没看过它用哪个模型。先存下，连上后请再确认一次。"
                        else "现在连不上 Mac，以上是上次看到的。连上后模型一致才会自动交出。")
                }
                SaveButton(if (process) "交给 Mac 收录并整理" else "交给 Mac 收录",
                    !asking && items.isNotEmpty() && !(process && conditions?.canSummarize == false)) {
                    try { mac.handToMac(items, request.action, conditions, request.articles) }
                    catch (_: LocalLibrary.Problem) { problem = notSaved; return@SaveButton }
                    request.handed(if (seen?.isCurrent == true) "已交给 Mac，进度在「我的 → Mac」" else "已在这台设备上排队，进度在「我的 → Mac」")
                    session.work { mac.run() }
                    close()
                }
                Meta("完成后结果随资料库同步回来。进度在「我的 → Mac」里看。")
            } else Text("还没有可以交的地方。请先到「我的」配对 Mac，或连接 Team、Cloud，再回来选。")
            problem?.let { Note(it) }
        }
    }
}

@Composable
internal fun BatchQueueSection(mac: MacSync) {
    val batches by mac.batches.collectAsStateWithLifecycle()
    if (batches.outbox.entries.isEmpty()) return
    val mobile = session
    val scope = rememberCoroutineScope()
    var again by remember { mutableStateOf<Pair<String, BatchTask.Conditions>?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    fun update(change: () -> Unit) {
        try { change() } catch (_: LocalLibrary.Problem) { problem = notSaved; return }
        problem = null
        mobile.work { mac.run() }
    }
    Panel {
        Text("交给 Mac 的批量任务", fontWeight = FontWeight.Medium)
        (batches.problem ?: problem)?.let { Note(it) }
        for (entry in batches.outbox.entries.asReversed()) {
            val count = entry.submit.items.size
            Text("$count 项 · " + if (entry.submit.action == BatchTask.Action.process) "收录并整理" else "收录")
            Meta(when {
                entry.stopping == true -> "正在停止，连上 Mac 后生效"
                entry.retrying == true -> "等待连上 Mac 后重试"
                else -> when (entry.state) {
                    MacState.queued -> "等待连上 Mac 后交出"
                    MacState.sent -> "Mac 在做：完成 ${entry.done}，未完成 ${entry.failed}，共 $count"
                    MacState.held -> "暂停，等你确认"
                    MacState.done -> "已结束：完成 ${entry.done}，未完成 ${entry.failed}"
                }
            })
            entry.note?.let { Note(it) }
            Row {
                if (entry.state == MacState.held && entry.stopping != true) PlainButton("核对并重新交") {
                    scope.launch {
                        val seen = mac.batchConditions()
                        if (seen?.isCurrent == true) {
                            problem = null
                            again = entry.id to seen.conditions
                        } else problem = "现在连不上 Mac，稍后再试。"
                    }
                }
                if (entry.state == MacState.done && entry.failed > 0 && entry.retrying != true)
                    PlainButton("重试没完成的") { update { mac.retryBatch(entry.id) } }
                val label = when {
                    entry.stopping == true || entry.state == MacState.done -> "移除"
                    entry.state == MacState.sent -> "停止"
                    else -> "取消这批"
                }
                PlainButton(label, Spark.colors.warm) { update { mac.removeBatch(entry.id) } }
            }
        }
    }
    again?.let { (id, conditions) ->
        Question({ again = null }, { PlainButton("交给 Mac") { again = null; update { mac.confirmBatch(id, conditions) } } },
            dismissButton = { PlainButton("取消") { again = null } }, title = { Text("重新交给 Mac？") },
            text = { Text("节目整理模型：${conditions.episodeModel}\n文章整理模型：${conditions.articleModel}") })
    }
}

@Composable
internal fun ServiceBatchSection(connection: Connection) {
    val mobile = session
    val queue = mobile.serviceBatches
    val snapshot by queue.state.collectAsStateWithLifecycle()
    val box = snapshot.outbox
    val owner = ServiceBatches.owner(connection)
    val waiting = box.due(owner)
    val mine = box.items(owner)
    val held = mine.filter { it.state == ServiceState.held }
    val failed = mine.filter { it.state == ServiceState.failed }
    val elsewhere = box.items.count { it.owner != owner && it.state != ServiceState.sent }
    if (waiting.isEmpty() && held.isEmpty() && failed.isEmpty() && elsewhere == 0) return
    val scope = rememberCoroutineScope()
    var asking by remember(connection) { mutableStateOf<ServiceOutbox.Terms?>(null) }
    var problem by remember(connection) { mutableStateOf<String?>(null) }
    fun edit(change: () -> Unit) {
        try { change(); problem = null } catch (_: IOException) { problem = notSaved }
    }
    Panel {
        if (waiting.isNotEmpty()) {
            Text("${waiting.size} 项在这台设备上等待交出")
            if (waiting.any { it.state == ServiceState.asked }) Meta("其中有的发出后没收到答复，服务可能已经收下。移除后不再核对。")
            Row {
                TextButton({ mobile.work { queue.run(connection) } }, enabled = !snapshot.isSending) { Text("现在交出") }
                TextButton({ edit { queue.remove(connection, setOf(ServiceState.queued, ServiceState.asked)) } }, enabled = !snapshot.isSending) {
                    Text("移除排队的", color = Spark.colors.warm)
                }
            }
            for (item in waiting.filter { it.note != null }.take(5)) {
                Text("${item.title}：${item.note}")
                TextButton({ edit { queue.remove(item.id) } }, enabled = !snapshot.isSending) { Text("移除", color = Spark.colors.warm) }
            }
        }
        if (held.isNotEmpty()) {
            Text("${held.size} 项暂停。${held.first().note.orEmpty()}")
            Row {
                TextButton({
                    scope.launch {
                        val now = queue.conditions(connection, held.first().video)
                        if (now.isCurrent && now.terms != null) {
                            problem = null
                            asking = now.terms
                        } else problem = now.problem ?: "现在连不上服务，稍后再试。"
                    }
                }, enabled = !snapshot.isSending) { Text("核对并重新交") }
                TextButton({ edit { queue.remove(connection, setOf(ServiceState.held)) } }, enabled = !snapshot.isSending) {
                    Text("移除", color = Spark.colors.warm)
                }
            }
        }
        if (failed.isNotEmpty()) {
            Text("${failed.size} 项没有交成：${failed.take(3).joinToString("、") { it.title }}。${failed.last().note.orEmpty()}")
            TextButton({ edit { queue.remove(connection, setOf(ServiceState.failed)) } }, enabled = !snapshot.isSending) { Text("知道了") }
        }
        if (elsewhere > 0) Meta("另有 $elsewhere 项是交给别的服务或账号的，重新连上那一个后继续。")
        if (snapshot.isSending) CircularProgressIndicator()
        (snapshot.problem ?: problem)?.let { Note(it) }
    }
    asking?.let { terms ->
        Question({ asking = null }, {
            if (terms.summarizes || held.any { it.action == BatchTask.Action.collect }) {
                PlainButton("交给${connection.service.title}") {
                    asking = null
                    edit {
                        queue.confirm(connection, terms)
                        mobile.work { queue.run(connection) }
                    }
                }
            }
        }, dismissButton = { PlainButton("取消") { asking = null } }, title = { Text("重新交出？") }, text = {
            Text(when {
                !terms.summarizes -> noModel
                terms.model != null -> "整理模型：${terms.model}，整理的费用由模型服务商向你收取。"
                else -> "由这台服务按它自己的设置处理，不另外产生模型费用。"
            })
        })
    }
}
