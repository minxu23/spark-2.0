package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*

internal sealed class ReadingPosition(val label: String) {
    data object Summary : ReadingPosition("摘要")
    data object Body : ReadingPosition("目录")
    data object End : ReadingPosition("文末")
    data class Chapter(val number: Int) : ReadingPosition("第${number}节")
}

internal enum class ContextTab { PEERS, CHAPTERS, NOTES, SHELF }

internal class ReadingRail {
    var tab by mutableStateOf(ContextTab.PEERS)
    val rows = LazyListState()
    var query by mutableStateOf("")
    val toc = ScrollState(0)
    val notes = ScrollState(0)
    val shelf = ScrollState(0)
    val tabs = ScrollState(0)
}

internal enum class RelatedScope(val label: String, val hint: String) {
    SHOW("往期节目", "搜索本节目"), EVENT("同场资料", "搜索本场会议"), SOURCE("同源文章", "搜索同源文章")
}

internal fun Connection.relatedScope(item: ShelfItem): RelatedScope? = when {
    !isLocal -> null
    item.category == "播客" -> RelatedScope.SHOW
    item.category == "会议" -> RelatedScope.EVENT
    item.category == "信息" && !item.source.isNullOrBlank() -> RelatedScope.SOURCE
    else -> null
}

internal fun Place.readerRail(item: ShelfItem) = readingRails.getOrPut(tab to item.key) { ReadingRail() }

@Composable
internal fun ReaderContext(host: Connection, place: Place, item: ShelfItem, modifier: Modifier,
                          contents: @Composable () -> Unit, notes: (@Composable () -> Unit)? = null,
                          close: () -> Unit = {}) {
    val category = item.category
    val scope = host.relatedScope(item) ?: return SideColumn(modifier, contents)
    val rail = remember(place, place.tab, item.key) { place.readerRail(item) }
    val current = if (rail.tab == ContextTab.NOTES && notes == null) ContextTab.CHAPTERS else rail.tab
    Column(modifier) {
        Row(Modifier.fillMaxWidth().horizontalScroll(rail.tabs), Arrangement.spacedBy(12.dp)) {
            BrainTab(scope.label, current == ContextTab.PEERS) { rail.tab = ContextTab.PEERS }
            BrainTab("章节", current == ContextTab.CHAPTERS) { rail.tab = ContextTab.CHAPTERS }
            if (notes != null) BrainTab("笔记", current == ContextTab.NOTES) { rail.tab = ContextTab.NOTES }
            BrainTab("书架", current == ContextTab.SHELF) { rail.tab = ContextTab.SHELF }
        }
        HorizontalDivider(color = Spark.colors.rule)
        when (current) {
            ContextTab.CHAPTERS -> Column(Modifier.weight(1f).verticalScroll(rail.toc).navigationBarsPadding().padding(bottom = 24.dp)) { contents() }
            ContextTab.NOTES -> Column(Modifier.weight(1f).verticalScroll(rail.notes).navigationBarsPadding().padding(bottom = 24.dp)) { notes?.invoke() }
            ContextTab.SHELF -> Column(Modifier.weight(1f).verticalScroll(rail.shelf).padding(bottom = railBottom())) {
                ShelfLinks(host, place) { side -> close(); place.tab = Place.Tab.REVIEW; place.open = null; place.look(side) }
            }
            ContextTab.PEERS -> key(host, item.key, category, item.source) {
                val change by host.changes.collectAsStateWithLifecycle()
                var retry by remember { mutableIntStateOf(0) }
                var group by remember { mutableStateOf<List<ShelfItem>?>(null) }
                var failed by remember { mutableStateOf(false) }
                val list = remember { host.contextList(ShelfFilter(category = category.orEmpty(), source = item.source.orEmpty())) }
                val state by list.state.collectAsStateWithLifecycle()
                LaunchedEffect(change, retry) {
                    failed = false
                    if (scope == RelatedScope.SOURCE) list.reload()
                    else {
                        val groups = host.gathered(category.orEmpty())
                        failed = groups == null
                        group = groups?.firstOrNull { g -> g.all.any { it.item.key == item.key } }?.all.orEmpty().map { it.item }
                    }
                }
                item.source?.takeIf { it.isNotBlank() }?.let { Meta(it) }
                SearchCapsule(rail.query, { rail.query = it; rail.rows.requestScrollToItem(0) }, scope.hint)
                if (rail.query.isBlank()) SideLine(item.title, "正读", isNow = true, run = close)
                val rows = remember(state.items, group, rail.query) {
                    (group ?: state.items).filter { it.key != item.key && it.title.contains(rail.query.trim(), true) }.distinctBy { it.key }
                }
                when {
                    failed || state.problem != null -> Note("资料读取失败", "重试") { retry++ }
                    group == null && !state.loaded -> Working("正在读取…")
                    rows.isEmpty() && !state.hasMore -> Meta(if (rail.query.isBlank()) "暂无其他资料" else "没有匹配的标题")
                    else -> LazyColumn(Modifier.weight(1f), state = rail.rows, contentPadding = PaddingValues(bottom = railBottom())) {
                        items(rows, key = { it.key.toString() }) { peer ->
                            SideLine(peer.title) { close(); host.page(peer); place.follow(peer.key) }
                        }
                        if (state.hasMore) item {
                            LaunchedEffect(state.items.size) { list.loadMore() }
                            Working("正在读取…")
                        }
                    }
                }
            }
        }
    }
}
