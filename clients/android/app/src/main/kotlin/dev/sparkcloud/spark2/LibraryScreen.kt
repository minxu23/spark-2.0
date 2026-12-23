package dev.sparkcloud.spark2

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.ShelfList
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** A list, or the article opened from it. */
@Composable
fun LibraryScreen(connection: Connection, list: ShelfList, place: Place, open: ShelfItem.Key?, rows: LazyListState,
                  covered: Boolean, show: (ShelfItem.Key?) -> Unit) {
    val page = open?.let(connection::page)
    if (page == null) Listing(connection, list, place, rows) { show(it.key) } else ReaderScreen(page, covered) { show(null) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Listing(connection: Connection, list: ShelfList, place: Place, rows: LazyListState, show: (ShelfItem) -> Unit) {
    val state by list.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var pulled by remember { mutableStateOf(false) }
    val words = place.search.trim()
    if (list.onlyToday) {
        LaunchedEffect(list) { if (!list.state.value.loaded) list.reload() }
        LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { list.refreshAfterMidnight() } }
    } else {
        LaunchedEffect(list, words) {
            val now = list.state.value
            if (now.loaded && words == now.query && now.problem == null) return@LaunchedEffect
            if (now.loaded || words.isNotEmpty()) delay(300)
            list.reload(words)
            rows.scrollToItem(0)
        }
    }

    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Column(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp).padding(top = 12.dp, bottom = 6.dp), Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Heading(if (list.onlyToday) "今天" else "书架", Spark.title)
                if (list.onlyToday) {
                    IconButton({ place.tab = Place.Tab.SHELF; place.searching = true }, Modifier.size(48.dp)) {
                        Icon(painterResource(R.drawable.search), "搜索", tint = Spark.colors.accent)
                    }
                }
            }
            if (!list.onlyToday) SearchField(place)
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                Meta(connection.service.title, Modifier.alignByBaseline())
                val now = if (list.onlyToday) todayText() else if (state.query.isEmpty()) null else "「${state.query.take(12)}」的结果"
                now?.let { Meta(it, Modifier.alignByBaseline()) }
            }
        }
        PullToRefreshBox(pulled, {
            pulled = true
            scope.launch { try { list.reload() } finally { pulled = false } }
        }, Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize(), rows, horizontalAlignment = Alignment.CenterHorizontally) {
                state.problem?.let { problem ->
                    item("problem") {
                        Inset {
                            Note(problem, "重试") {
                                scope.launch {
                                    if (state.loaded && state.hasMore && (list.onlyToday || words == state.query)) list.loadMore()
                                    else list.reload(if (list.onlyToday) "" else words)
                                }
                            }
                        }
                    }
                }
                if (state.loaded && state.items.isEmpty() && !state.loading) item("empty") { Inset { Empty(connection, list, state.query, place) } }
                items(state.items, { "${it.kind} ${it.id}" }) { ItemRow(it, list.onlyToday) { show(it) } }
                if (state.hasMore && state.problem == null) item("more ${state.items.size}") {
                    LaunchedEffect(Unit) { scope.launch { list.loadMore() } }
                    Box(Modifier.fillMaxWidth().padding(16.dp), Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                    }
                }
            }
            if (state.loading && !state.loaded && !pulled) Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
    }
}

@Composable
private fun SearchField(place: Place) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(place.searching) {
        if (place.searching) {
            focus.requestFocus()
            keyboard?.show()
            place.searching = false
        }
    }
    Field(place.search, { place.search = it }, "搜索标题和正文", Modifier.focusRequester(focus), "搜索标题和正文",
          keyboard = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
          trailing = if (place.search.isEmpty()) null else ({ PlainButton("清除") { place.search = "" } }))
}

@Composable
private fun Inset(content: @Composable () -> Unit) = Box(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp, vertical = 8.dp)) { content() }

@Composable
private fun Empty(connection: Connection, list: ShelfList, query: String, place: Place) = when {
    list.onlyToday -> Note("今天还没有更新的资料。", "看全部资料") { place.tab = Place.Tab.SHELF }
    query.isEmpty() -> Note("这个空间里还没有资料。在电脑上收录或整理后，会显示在这里。")
    else -> Note("没有找到「$query」。搜索范围是你在 ${connection.service.title} 上有权限阅读的标题和正文。")
}

@Composable
private fun ItemRow(item: ShelfItem, today: Boolean, show: () -> Unit) =
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = show).padding(horizontal = 21.dp)) {
        Column(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 12.dp), Arrangement.spacedBy(5.dp)) {
            Text(item.title, fontWeight = FontWeight.Medium, maxLines = 4, overflow = TextOverflow.Ellipsis)
            Meta(item.kind.title + " · " + if (today) timeText(item.updated) else dayText(item.updated))
        }
        HorizontalDivider(color = Spark.colors.rule)
    }
