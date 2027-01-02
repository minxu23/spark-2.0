package dev.sparkcloud.spark2

import android.content.pm.PackageManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import androidx.window.layout.WindowMetricsCalculator
import dev.sparkcloud.spark2.core.CloudResearch
import dev.sparkcloud.spark2.core.CloudResearchEntry
import dev.sparkcloud.spark2.core.CloudResearchFound
import dev.sparkcloud.spark2.core.CloudResearchTask
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.ReadingProblem
import dev.sparkcloud.spark2.core.ResearchProgress
import dev.sparkcloud.spark2.core.ResearchTask.Kind
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ServiceMode
import dev.sparkcloud.spark2.core.ShelfItem
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
internal fun ColumnScope.CloudResearchPage(connection: Connection, place: Place, look: Side, covered: Boolean, back: () -> Unit) {
    val session = session
    val service by session.connection.collectAsStateWithLifecycle()
    val activity = LocalActivity.current ?: return
    val model = remember(service, activity) {
        // 合上时没有 FoldingFeature，用铰链特性识别折叠屏，用最大显示范围识别分屏中的平板。
        val bounds = WindowMetricsCalculator.getOrCreate().computeMaximumWindowMetrics(activity).bounds
        val phone = !activity.packageManager.hasSystemFeature(PackageManager.FEATURE_SENSOR_HINGE_ANGLE) &&
            minOf(bounds.width(), bounds.height()) < 600 * activity.resources.displayMetrics.density
        session.cloudResearch(phone)
    }
    SubTop(if (look is Side.Findings) "跟踪发现" else "云端研究", back)
    val remote = service
    if (model == null || remote == null) {
        val mac = session.mac?.state?.collectAsStateWithLifecycle()?.value
        Wide {
            Note(if (remote?.service == ServiceMode.PERSONAL || mac?.isPaired == true)
                "现在连接的是自己的Mac。云端研究要连接Spark Cloud或Spark Team，关上这台设备和Mac也会继续。"
            else "还没有连接Spark Cloud或Spark Team。在“我的”里连接后，就能在这里发起研究，关上这台设备也会继续。")
        }
        return
    }
    val state by model.state.collectAsStateWithLifecycle()
    fun open(key: ShelfItem.Key, title: String, at: Long) {
        val target = key.copy(isAway = connection.isLocal)
        // A new report can arrive before the shelf lists it.
        if (connection.page(target) == null) remote.page(ShelfItem(key.kind, key.id, title, 0, at))
        place.open = target
    }
    if (look is Side.Findings) {
        val task = state.tasks.orEmpty().firstOrNull { it.id == look.id } ?: return
        CloudFindings(model, task, state.hasSmallModel, ::open)
        return
    }
    val owner = LocalLifecycleOwner.current
    if (!covered && place.open == null) LaunchedEffect(owner, model) {
        owner.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            model.load()
            while (true) {
                delay(20_000)
                if (model.state.value.isWatching) model.load()
            }
        }
    }
    val scope = rememberCoroutineScope()
    var ending by remember(model) { mutableStateOf<CloudResearchTask?>(null) }
    ending?.let { task ->
        Question({ ending = null }, {
            PlainButton("停止", Spark.colors.warm) { ending = null; scope.launch { model.stop(task) } }
        }, dismissButton = { PlainButton("取消") { ending = null } }, title = { Text("停止这项研究？") },
            text = { Text(if (task.kind == Kind.topic) "停止后不能接着做，已经花掉的费用不会退回。" else "停止后不再查看新资料，已有的发现会保留。") })
    }
    ResearchLines(model::load) {
        state.problem?.let { message -> item { Wide { Note(message, "重试") { scope.launch { model.load() } } } } }
        state.entry?.words?.let { words -> item { Wide { Note(words) } } }
        if (state.canBegin) item {
            Wide {
                Spacer(Modifier.height(12.dp))
                PrimaryButton(if (state.uncertain == null) "发起研究" else "继续刚才的发起", !state.busy) {
                    place.over = Place.Over.CloudForm(model)
                }
                Meta("由${remote.service.title}完成，关上这台设备也会继续。", Modifier.padding(vertical = 10.dp))
                RowDivider()
            }
        }
        val tasks = state.tasks
        if (tasks == null && state.loading && state.entry == null) item { Working("正在读取…") }
        if (tasks?.isEmpty() == true) item { Wide { Meta("还没有云端研究。") } }
        items(tasks.orEmpty(), key = { it.id }) { task ->
            Wide {
                Column(Modifier.padding(vertical = 10.dp), Arrangement.spacedBy(5.dp)) {
                    Meta(if (task.kind == Kind.topic) "专题研究" else "定期跟踪")
                    Text(task.question.replace("\n", "、"), style = Spark.row, fontWeight = FontWeight.Medium,
                        maxLines = 3, overflow = TextOverflow.Ellipsis)
                    val failed = task.progress.state in listOf(ResearchProgress.State.refused, ResearchProgress.State.failed)
                    Text(task.words, color = if (failed) Spark.colors.warm else Spark.colors.muted, style = Spark.meta)
                    if (task.kind == Kind.topic) Meta("${task.materials}篇资料，${task.spending}，上限${CloudResearch.dollars(task.limit)}")
                    Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        task.progress.result?.let { id ->
                            PlainButton("看报告") { open(ShelfItem.Key(ResourceKind.DOC, id), task.question, task.progress.at) }
                        }
                        if (task.kind == Kind.tracking) PlainButton("看发现") { place.look(Side.Findings(task.id)) }
                        if (task.isOpen) {
                            if (task.id in state.stopping) Meta("正在停止…")
                            else PlainButton("停止") { ending = task }
                        }
                    }
                }
                RowDivider()
            }
        }
    }
}

@Composable
internal fun CloudResearchForm(model: CloudResearch, close: () -> Unit) {
    val state by model.state.collectAsStateWithLifecycle()
    var picking by remember { mutableStateOf(false) }
    if (picking) {
        CloudMaterialPicker(model, state) { picking = false }
        return
    }
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val dismiss = { if (!model.state.value.busy) close() }
    BackHandler { dismiss() }
    Sheet("发起云端研究", "关闭", dismiss) {
        val topic = state.kind == Kind.topic
        val locked = state.busy || state.uncertain != null
        state.entry?.words?.let { Meta(it) }
        if (state.entry == CloudResearchEntry.ready && state.canTrack) {
            if (locked) Meta(if (topic) "专题研究" else "定期跟踪")
            else Pills(listOf(Kind.topic to "专题研究", Kind.tracking to "定期跟踪"), state.kind) { model.kind = it }
        }
        val hint = if (topic) "想弄清什么问题？" else "要跟踪的名称，每行一个"
        Field(state.question, { model.question = it }, hint, Modifier.heightIn(min = 108.dp).semantics { if (locked) disabled() },
            hint = hint, lines = 8, locked = locked)
        if (topic) {
            Meta("只用你选的资料，由你在服务上选的模型整理，写成一份带原文依据的报告。")
            val count = if (state.picked.isEmpty()) "未选" else "${state.picked.size}篇"
            if (locked) Fact("选择资料", count)
            else Entry("选择资料", detail = count, horizontalPadding = 0.dp) { picking = true }
            if (state.isPhone || state.picked.size > state.most) Meta(state.tooMany)
            state.left.forEach {
                Text(it.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Meta("这篇不能用于研究，不会包括在内")
            }
            state.offer?.takeIf { it.canStart }?.let { offer ->
                Fact("模型", offer.model.name)
                Fact("最多花费", CloudResearch.dollars(offer.most))
                Fact("今天还能用", CloudResearch.dollars(offer.left))
                Meta("会用${offer.usable.size}篇资料。上限按最坏情况计算，实际按模型服务商的账单向你收取，到上限就停。" +
                    (if (offer.takesLonger) "今天的额度可能不够，没做完的明天接着做。" else "") +
                    (if (offer.skipped > 0) "有${offer.skipped}个段落太长，不会用到。" else ""))
            }
        } else Meta("每个名称2到60个字。每天看一次你在服务上的新资料，不花模型费用，一年后到期。" +
            if (state.hasSmallModel) "先按名称查找，再由服务上的小模型补查。" else "只按名称查找，换了说法的资料可能会漏掉。")
        state.note?.let { Text(it, color = Spark.colors.warm) }
        val prepare = state.uncertain == null && topic && state.offer?.canStart != true
        val action = when {
            state.busy -> "请稍候…"
            state.uncertain != null -> "再试一次"
            !topic -> "开始跟踪"
            prepare -> "核对资料和费用"
            else -> "同意并开始"
        }
        PrimaryButton(action, !state.busy && (state.uncertain != null || state.canPrepare)) {
            focus.clearFocus()
            scope.launch {
                if (prepare) model.prepare() else if (model.start()) close()
            }
        }
    }
}

@Composable
private fun CloudMaterialPicker(model: CloudResearch, state: CloudResearch.State, back: () -> Unit) {
    var query by remember { mutableStateOf("") }
    var full by remember { mutableStateOf(false) }
    BackHandler { back() }
    SheetFrame("已选${state.picked.size}/${state.most}篇", "返回", back) {
        Wide {
            Field(query, { query = it }, "搜索自己的文章", hint = "搜索自己的文章")
            if (full) Note(state.tooMany)
        }
        key(query) {
            var rows by remember { mutableStateOf(emptyList<ShelfItem>()) }
            var next by remember { mutableStateOf<String?>("") }
            var problem by remember { mutableStateOf<String?>(null) }
            problem?.let { Wide { Note(it, "重试") { problem = null } } }
            LazyColumn(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
                items(rows) { article ->
                    val on = state.has(article)
                    Wide {
                        Row(Modifier.fillMaxWidth().toggleable(on, role = Role.Checkbox) { full = !model.toggle(article) }
                            .heightIn(min = 48.dp).padding(vertical = 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                            Checkbox(on, onCheckedChange = null)
                            Column {
                                Text(article.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                article.source?.takeIf { it.isNotEmpty() }?.let { Meta(it) }
                            }
                        }
                        RowDivider()
                    }
                }
                if (problem == null) next?.let { after ->
                    item {
                        Working("正在读取…")
                        LaunchedEffect(after) {
                            if (after.isEmpty() && query.isNotEmpty()) delay(350)
                            try {
                                val page = model.shelf(query, after)
                                rows = (rows + page.items).distinctBy { it.key }
                                next = page.next?.takeUnless { it == after }
                            } catch (error: ReadingProblem) {
                                problem = CloudResearch.words(error)
                            }
                        }
                    }
                }
                if (next == null && rows.isEmpty()) item {
                    Wide { Meta(if (query.isEmpty()) "服务上还没有你自己的文章。" else "没有找到。") }
                }
            }
        }
    }
}

@Composable
private fun ColumnScope.CloudFindings(model: CloudResearch, task: CloudResearchTask, smallModel: Boolean,
                                      open: (ShelfItem.Key, String, Long) -> Unit) {
    val scope = rememberCoroutineScope()
    var found by remember { mutableStateOf<CloudResearchFound?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    suspend fun load() {
        try {
            found = model.findings(task.id)
            problem = null
        } catch (error: ReadingProblem) {
            problem = CloudResearch.words(error)
        }
    }
    LaunchedEffect(model, task.id) { load() }
    ResearchLines({ load() }) {
        problem?.let { message -> item { Wide { Note(message, "重试") { scope.launch { load() } } } } }
        item { Wide { Text(task.question.replace("\n", "、")) } }
        val result = found
        if (result == null && problem == null) item { Working("正在读取…") }
        if (result != null) {
            result.note(smallModel)?.let { note -> item { Wide { Note(note) } } }
            items(result.items, key = { it.id }) { item ->
                LineRow(item.words, shortDay(item.at), item.title.orEmpty().ifEmpty { "已移除的资料" },
                    open = item.target?.let { key -> { open(key, item.title.orEmpty(), item.at) } })
            }
            if (result.items.isEmpty()) item { Wide { Meta(if (task.isOpen) "还没有发现。每天查看一次新资料。" else "跟踪期间没有发现。") } }
        }
    }
}
