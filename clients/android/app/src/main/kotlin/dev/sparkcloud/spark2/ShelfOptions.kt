package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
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
    val options by key(scope, retry, find.words) {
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
                        Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                            BrainTab("不限年份", draft.year == null) { draft = draft.copy(year = null, month = null) }
                            values.years.forEach { year -> BrainTab(year.toString(), year == draft.year) { draft = draft.copy(year = year, month = null) } }
                        }
                        if (draft.year != null) Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                            BrainTab("全年", draft.month == null) { draft = draft.copy(month = null) }
                            for (month in 1..12) BrainTab("${month}月", month == draft.month) { draft = draft.copy(month = month) }
                        }
                        BrainLine("来源", draft.source.ifBlank { "选择来源" }) { words = ""; picking = true }
                        SideTitle("阅读状态")
                        Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(20.dp)) {
                            BrainTab("不限", draft.opened == null) { draft = draft.copy(opened = null) }
                            BrainTab("未打开", draft.opened == false) { draft = draft.copy(opened = false) }
                            BrainTab("已打开", draft.opened == true) { draft = draft.copy(opened = true) }
                        }
                        SideTitle("排序")
                    }
                    item {
                        Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                            ShelfOrder.entries.forEach { order -> BrainTab(order.title, order == sort) { sort = order } }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                    PlainLink("重置") { draft = find.cleared; sort = ShelfOrder.NEWEST }
                    PlainButton(if (values.limited) "应用筛选" else "应用（${values.count} 篇）") {
                        find.applyScope(draft, sort)
                    }
                }
            }
        }
    }
}
