package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.draw.clip
import androidx.compose.material3.Text
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.*

internal class ShelfDraft(filter: ShelfFilter, order: ShelfOrder) {
    var filter by mutableStateOf(filter)
    var order by mutableStateOf(order)
    var picking by mutableStateOf(false)
    var query by mutableStateOf("")
}

/** Draft choices stay separate from the list behind this sheet until Apply. */
@Composable
internal fun ShelfOptions(connection: Connection, find: Place.Find, cancelDirect: () -> Unit) {
    val choices = find.options ?: return
    var draft by choices::filter
    var sort by choices::order
    var picking by choices::picking
    var words by choices::query
    val focus = remember { FocusRequester() }
    val manager = LocalFocusManager.current
    LaunchedEffect(choices) {
        manager.clearFocus(force = true)
        withFrameNanos { }
        focus.requestFocus()
    }
    var retry by remember { mutableIntStateOf(0) }
    val scope = draft
    val changes by connection.changes.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val options by key(connection, changes, stamp, scope, retry, find.words) {
        produceState<Result<LocalLibrary.BrowsingOptions>?>(null) {
            value = try { Result.success(requireNotNull(connection.browsingOptions(scope, find.words))) }
            catch (failure: ReadingProblem) { Result.failure(failure) }
            catch (failure: LocalLibrary.Problem) { Result.failure(failure) }
        }
    }
    val back = { if (picking) picking = false else if (find.direct) cancelDirect() else find.filtering = false }
    BackHandler(onBack = back)
    val wide = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp >= 600
    Box(Modifier.fillMaxSize().imePadding(), if (wide) Alignment.Center else Alignment.BottomCenter) {
        Box(Modifier.matchParentSize().background(Color(0x550A101E)).clickable(onClickLabel = "取消筛选", onClick = back))
        Column(Modifier.focusRequester(focus).focusProperties { onExit = { cancelFocusChange() } }.focusGroup().widthIn(max = 510.dp).fillMaxWidth().fillMaxHeight(if (picking) 0.8f else 0.64f)
            .pointerInput(Unit) {}.clip(if (wide) RoundedCornerShape(23.dp) else RoundedCornerShape(topStart = 23.dp, topEnd = 23.dp))
            .background(Spark.colors.paper).navigationBarsPadding().padding(horizontal = 18.dp)) {
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text(if (picking) "选择来源" else "筛选与排序", style = Spark.sub)
                PlainButton(if (picking) "返回" else "取消", run = back)
            }
            val values = options?.getOrNull()
            if (values == null) {
                if (options == null) Working("正在读取…") else Note("暂时无法获取筛选项", "重试") { retry++ }
                return@Column
            }
            if (picking) {
                BrainBlock { SearchCapsule(words, { words = it }, "搜索来源名称") }
                val matching = remember(values, words) { values.sources.filter { it.name.contains(words.trim(), true) } }
                LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(vertical = 6.dp)) {
                    item { SideLine("全部来源", isNow = draft.source.isEmpty()) { draft = draft.copy(source = ""); picking = false } }
                    if (matching.isEmpty()) item { Meta("没有匹配的来源") }
                    items(matching, key = { it.name }) { source ->
                        SideLine(source.name, "${source.count} 篇", draft.source == source.name) {
                            draft = draft.copy(source = source.name)
                            picking = false
                        }
                    }
                }
            } else {
                LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(vertical = 6.dp)) {
                    item {
                        SideTitle("收录时间")
                        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(10.dp)) {
                            DateChoice(draft.year?.let { "$it 年" } ?: "不限年份",
                                draft.year, listOf(null) + values.years, { it?.toString() ?: "不限年份" }) {
                                draft = draft.copy(year = it, month = null)
                            }
                            DateChoice(draft.month?.let { "${it}月" } ?: "全年",
                                draft.month, if (draft.year == null) emptyList() else listOf(null) + (1..12), { it?.let { m -> "${m}月" } ?: "全年" }) {
                                draft = draft.copy(month = it)
                            }
                        }
                        BrainLine("来源", draft.source.ifBlank { "选择来源" }) { words = ""; picking = true }
                        SideTitle("阅读状态")
                        FilterSegments(listOf(null, false, true), draft.opened, {
                            when (it) { null -> "不限"; true -> "已打开"; false -> "未打开" }
                        }) { draft = draft.copy(opened = it) }
                        SideTitle("排序")
                    }
                    item {
                        FilterSegments(ShelfOrder.entries, sort, { it.title }) { sort = it }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                    PlainLink("重置") { draft = find.cleared; sort = ShelfOrder.NEWEST }
                    androidx.compose.material3.Button(
                        onClick = { find.applyScope(draft, sort) },
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = androidx.compose.material3.ButtonDefaults.buttonColors(
                            containerColor = Spark.colors.control, contentColor = Spark.colors.paper)
                    ) {
                        Text(if (values.limited) "应用筛选" else "应用（${values.count} 篇）", style = Spark.body)
                    }
                }
            }
        }
    }
}

@Composable
private fun RowScope.DateChoice(label: String, selected: Int?, options: List<Int?>, title: (Int?) -> String, choose: (Int?) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box(Modifier.weight(1f)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(10.dp))
            .background(Spark.colors.side).clickable(enabled = options.isNotEmpty()) { expanded = true }.padding(horizontal = 12.dp),
            Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(label, style = Spark.note, color = if (options.isEmpty()) Spark.colors.muted else Spark.colors.ink)
            Text("⌄", color = Spark.colors.muted)
        }
        androidx.compose.material3.DropdownMenu(expanded, { expanded = false }, containerColor = Spark.colors.paper) {
            options.forEach { value ->
                androidx.compose.material3.DropdownMenuItem(text = { Text(title(value), color = if (selected == value) Spark.colors.accent else Spark.colors.ink) },
                    trailingIcon = { if (selected == value) Text("✓", color = Spark.colors.accent) },
                    onClick = { expanded = false; choose(value) })
            }
        }
    }
}

@Composable
private fun <T> FilterSegments(items: List<T>, selected: T, label: (T) -> String, select: (T) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Spark.colors.side)) {
        val minimum = maxWidth / items.size
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            items.forEach { item ->
                val active = item == selected
                Box(Modifier.widthIn(min = minimum).heightIn(min = 48.dp).padding(3.dp)
                    .clip(RoundedCornerShape(8.dp)).background(if (active) Spark.colors.segment else Color.Transparent)
                    .selectable(active, role = androidx.compose.ui.semantics.Role.Tab) { select(item) }.padding(horizontal = 10.dp),
                    contentAlignment = Alignment.Center) {
                    Text(label(item), style = Spark.note, color = if (active) Spark.colors.accent else Spark.colors.ink)
                }
            }
        }
    }
}
