package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun TaskProgress(service: Connection, place: Place, covered: Boolean) {
    val list = service.tasks.list
    val shown by list.state.collectAsStateWithLifecycle()
    LaunchedEffect(service, covered) {
        if (!covered) do {
            if (!service.tasks.state.value.working) list.load()
            delay(30000)
        } while (list.state.value.value.orEmpty().any { it.active })
    }
    val count = shown.value.orEmpty().count { it.active && it.state != "paused" }
    if (count > 0 && shown.problem == null) PlainButton("服务正在整理${count}个节目") {
        place.over = Place.Over.Tasks(service)
    }
}

@Composable
fun ServiceTasksScreen(service: Connection, place: Place) {
    val tasks = service.tasks
    val shown by tasks.list.state.collectAsStateWithLifecycle()
    val state by tasks.state.collectAsStateWithLifecycle()
    var cancel by remember(service) { mutableStateOf<ServiceJob?>(null) }
    var filter by remember(service) { mutableIntStateOf(0) }
    val close = { place.over = null }
    BackHandler(onBack = close)
    DisposableEffect(service) { onDispose { tasks.dismiss() } }
    val scope = rememberCoroutineScope()
    val refresh = { scope.launch { tasks.list.load() }; Unit }
    LaunchedEffect(service) {
        do {
            if (!tasks.state.value.working && tasks.state.value.offer == null && cancel == null) tasks.list.load()
            delay(15000)
        } while (tasks.list.state.value.value.orEmpty().any { it.active })
    }
    val rows = shown.value.orEmpty().filter {
        when (filter) {
            1 -> it.active
            2 -> it.state in setOf("failed", "cancelled")
            3 -> it.state == "done"
            else -> true
        }
    }
    SheetFrame("任务中心", "关闭", close, {
        if (!state.working && !shown.loading) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                PlainButton("新建任务") { place.over = Place.Over.Inbox }
                PlainButton("刷新", run = refresh)
            }
        }
    }) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item { ServiceBatchSection(service) }
            item {
                Meta("${service.service.title} · 最近100个任务")
                LazyRow(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    itemsIndexed(listOf("全部", "未完成", "失败或取消", "完成")) { i, label ->
                        PlainButton(if (filter == i) "✓ $label" else label) { filter = i }
                    }
                }
                if (state.working) Meta("正在确认任务状态…")
                if (shown.loading) Meta("正在刷新…")
                state.problem?.let { Note(it) }
                shown.problem?.let { Note(it, "刷新", refresh) }
                if (rows.isEmpty() && !shown.loading && shown.problem == null) Meta("暂无任务")
            }
            items(rows, key = { it.id }) { task ->
                Panel {
                    Text(task.name)
                    Meta(task.label)
                    if (shown.problem == null && !state.working && !shown.loading) {
                        if (task.readable) PlainButton("打开结果") {
                            val row = ShelfItem(ResourceKind.JOB, task.id, task.name, task.revision,
                                task.updated ?: task.created, owner = service.info.member)
                            place.show(service.page(row).key)
                        }
                        task.actions().forEach { action ->
                            PlainButton(if (action == JobAction.RETRY && task.state == "done") "补写小结" else action.title) {
                                if (action == JobAction.CANCEL) cancel = task else tasks.request(task, action)
                            }
                        }
                    }
                }
            }
        }
    }
    cancel?.let { job ->
        Question({ cancel = null }, { PlainButton("确认取消") { cancel = null; tasks.request(job, JobAction.CANCEL) } },
            { PlainButton("返回") { cancel = null } }, { Text("取消这个任务？") }, { Text(job.name) })
    }
    state.offer?.let { offer ->
        Question(tasks::dismiss, { PlainButton("确认提交") { tasks.request(offer.task, JobAction.RETRY, offer) } },
            { PlainButton("取消", run = tasks::dismiss) }, { Text("确认使用付费模型？") },
            { Text("《${offer.task.name}》将${SparkText.spaced("使用", listOfNotNull(offer.provider, offer.model).joinToString(" / "))}，模型费用由你的成员账户承担。") })
    }
}
