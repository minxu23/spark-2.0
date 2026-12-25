package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.ReadingFlag
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.ShelfOrder
import dev.sparkcloud.spark2.core.Subscriptions
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** What is new today, a few to begin with, and where reading stopped. */
@Composable
fun TodayScreen(connection: Connection, place: Place, covered: Boolean) =
    Panes(connection, place, place.today?.let(connection::page), covered, { place.today = null }) { Today(connection, place, covered) }

@Composable
private fun Today(connection: Connection, place: Place, covered: Boolean) {
    val session = (LocalContext.current.applicationContext as SparkApp).session
    val list = connection.today
    val scope = rememberCoroutineScope()
    val work = remember(connection) { RowWork() }
    val brief by connection.brief.state.collectAsStateWithLifecycle()
    var resumed by remember(connection) { mutableStateOf<ShelfItem?>(null) }
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val shown by list.state.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val asksLibrary = asksForLibrarySync(session)
    val asksNotes = connection.store.syncs.collectAsStateWithLifecycle().value == null && remember(stamp) { connection.sync.asks }
    // It may have been read to its end or moved to the trash.
    LaunchedEffect(connection, stamp, changes, shown.items) { resumed = connection.resumed() }
    LaunchedEffect(connection) { if (connection.hasBrief) connection.brief.load() }
    LaunchedEffect(list) { if (!list.state.value.loaded) list.reload() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { list.refreshAfterMidnight() } }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Bar("今天", connection, place, null) { ListMenu(connection, list, place, work, today = true) }
        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(bottom = 6.dp), Arrangement.SpaceBetween) {
            Meta(connection.title)
            Meta(todayText())
        }
        val picked = brief.value?.let { value -> listOfNotNull(value.edition) + value.items }.orEmpty()
        // With so little there is nothing to choose from.
        val hasBrief = picked.isNotEmpty() && (brief.value?.total ?: 0) > 3
        Rows(connection, list, place, place.todayRows, Modifier.weight(1f), today = true, work = work, covered = covered, head = if (hasBrief) "brief" else resumed?.let { "resumed" }, reload = {
            list.reload()
            if (connection.hasBrief) connection.brief.load()
            // Goes on by itself when the person leaves the page.
            if (connection.isLocal) session.work { session.subscriptions?.check() }
        }, empty = {
            Note(if (connection.isLocal) "最近一周还没有新内容。点右上角的加号存一个网页或写一条随手记，也可以在其他应用里分享到 Spark。" else "最近一周还没有更新的资料。", "看全部资料") { place.open(ShelfFilter()) }
        }, show = { place.today = it.key }) {
            if (asksLibrary) item("sync") { Inset { LibrarySyncQuestion(session) } }
            if (!connection.isLocal && asksNotes) item("notes sync") { Inset { NoteSyncQuestion(connection) } }
            if (connection.isLocal) session.subscriptions?.let { item("feeds") { FeedStatus(it) { place.over = Place.Over.Feeds } } }
            if (connection.isLocal) session.episodes?.let { item("episodes") { EpisodeStatus(it) { place.over = Place.Over.Jobs } } }
            if (hasBrief) {
                item("brief") { SectionTitle("今日简报", "未读 ${brief.value?.unread} 篇") }
                items(picked, { "brief ${it.key}" }) { ItemRow(connection, it, open = place.today) { place.today = it.key } }
            }
            resumed?.let { item ->
                item("resumed title") { SectionTitle("继续阅读") }
                item("resumed") { ItemRow(connection, item, open = place.today) { place.today = item.key } }
            }
            if (hasBrief || resumed != null) item("today") { SectionTitle("最新更新") }
        }
    }
}

/** The overview of the shelf, one of its parts, and the article. */
@Composable
fun ShelfScreen(connection: Connection, place: Place, covered: Boolean) = Panes(connection, place, place.shelf?.let(connection::page), covered, { place.shelf = null }) {
    val part = place.part
    if (part == null && connection.hasFacets) Overview(connection, place) else Part(connection, place, part ?: ShelfFilter(), covered)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Overview(connection: Connection, place: Place) {
    val session = (LocalContext.current.applicationContext as SparkApp).session
    val state by connection.facets.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    LaunchedEffect(connection, stamp) { connection.facets.load() }
    val facets = state.value
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Bar("书架", connection, place, null)
        PullToRefreshBox(false, { scope.launch { connection.facets.load() } }, Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
                state.problem?.let { item { Inset { Note(it, "重试") { scope.launch { connection.facets.load() } } } } }
                val feeds = session.subscriptions
                item { PartRow("全部资料", facets?.total) { place.open(ShelfFilter()) } }
                if (connection.isLocal && feeds != null) item { FeedsRow(feeds, stamp) { place.over = Place.Over.Feeds } }
                if (facets != null) {
                    if (facets.categories.isNotEmpty()) item { SectionTitle("分类") }
                    items(facets.categories, { "category ${it.name}" }) { category ->
                        val filter = ShelfFilter(category = category.name.ifEmpty { ShelfFilter.UNCATEGORIZED })
                        PartRow(filter.title, category.count) { place.open(filter) }
                    }
                    facets.lists?.takeIf { connection.hasLists }?.let { lists ->
                        item { SectionTitle("收藏") }
                        listOf(ShelfFilter.Collected.STARRED to lists.starred, ShelfFilter.Collected.LATER to lists.later, ShelfFilter.Collected.NOTES to lists.notes)
                            .forEach { (list, count) -> item(list) { ShelfFilter(list = list).let { PartRow(it.title, count) { place.open(it) } } } }
                    }
                }
                if (connection.isLocal) item { PartRow("废纸篓", null) { place.over = Place.Over.Trash } }
            }
            if (state.loading && facets == null) Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
    }
}

@Composable
private fun FeedsRow(subscriptions: Subscriptions, stamp: Int, open: () -> Unit) {
    val state by subscriptions.state.collectAsStateWithLifecycle()
    LaunchedEffect(subscriptions, stamp, state.progress == null) {
        subscriptions.open()
        // Every letter of a note counts as a change.
        if (state.tallies.isNotEmpty()) delay(500)
        subscriptions.count()
    }
    val unread = state.unread()
    PartRow("订阅", if (unread > 0) "$unread 篇没读" else "", open)
}

@Composable
private fun PartRow(title: String, count: Int?, open: () -> Unit) = PartRow(title, count?.toString().orEmpty(), open)

@Composable
private fun PartRow(title: String, detail: String, open: () -> Unit) =
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = 21.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(title, fontWeight = FontWeight.Medium)
            if (detail.isNotEmpty()) Meta(detail)
        }
        HorizontalDivider(color = Spark.colors.rule)
    }

@Composable
private fun Part(connection: Connection, place: Place, part: ShelfFilter, covered: Boolean) {
    val list = connection.list(part)
    val state by list.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val rows = place.rows(part)
    val words = place.search.trim()
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val order = if (connection.isLocal) look.shelfOrder else ShelfOrder.NEWEST
    val work = remember(list) { RowWork() }
    BackHandler(!covered && connection.hasFacets) { place.open(null) }
    LaunchedEffect(list, words, order) {
        val now = list.state.value
        if (list.answers(words, order)) {
            if (list.isStale) list.reload()
            return@LaunchedEffect
        }
        if (words != now.query) delay(300)
        list.reload(words, order = order)
        rows.scrollToItem(0)
    }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Bar(part.title, connection, place, if (connection.hasFacets) ({ place.open(null) }) else null) { ListMenu(connection, list, place, work, today = false) }
        Column(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp)) {
            SearchField(place, connection.isLocal)
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
                if (connection.hasLists && part.list == ShelfFilter.Collected.ALL) {
                    val unread = state.filter.list == ShelfFilter.Collected.UNREAD
                    Choice("全部", !unread) { scope.launch { list.choose(state.filter.copy(list = part.list)) } }
                    Choice("未读", unread) { scope.launch { list.choose(state.filter.copy(list = ShelfFilter.Collected.UNREAD)) } }
                }
                if (connection.hasFacets && part.source.isEmpty()) Sources(connection, state.filter.source) { scope.launch { list.choose(state.filter.copy(source = it)) } }
                if (state.query.isNotEmpty()) Meta("找到 ${state.items.size} 篇" + if (state.hasMore || state.isCut) "以上" else "")
                val changes by connection.changes.collectAsStateWithLifecycle()
                if (connection.isLocal && state.query.isNotEmpty() && !state.loading && changes != state.change) PlainButton("资料库有变化，重新搜索") { scope.launch { list.reload() } }
            }
        }
        Rows(connection, list, place, rows, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(words) }, empty = {
            when {
                state.query.isNotEmpty() -> Note(if (connection.isLocal) "没有找到「${state.query}」。搜过标题、正文、划线和你的笔记。" + if (state.filter == ShelfFilter()) "" else "现在只搜索筛选出的资料。" else "没有找到「${state.query}」。搜索范围是你在 ${connection.service.title} 上有权限阅读的标题和正文。")
                state.filter.list == ShelfFilter.Collected.UNREAD -> Note("都读完了。")
                connection.isLocal && part == ShelfFilter() -> Note("资料库还是空的。", "收录第一篇") { place.over = Place.Over.Add }
                connection.isLocal -> Note("这里还没有资料。")
                else -> Note("这个空间里还没有资料。在电脑上收录或整理后，会显示在这里。")
            }
        }, show = { place.shelf = it.key })
    }
}

@Composable
fun Choice(title: String, on: Boolean, choose: () -> Unit) =
    Box(Modifier.heightIn(min = 48.dp).clickable(role = Role.Tab, onClick = choose).semantics { selected = on }.padding(horizontal = 8.dp), Alignment.Center) {
        Text(title, color = if (on) Spark.colors.accent else Spark.colors.ink, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
    }

@Composable
private fun Sources(connection: Connection, chosen: String, choose: (String) -> Unit) {
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val sources = facets.value?.sources.orEmpty()
    LaunchedEffect(connection) { if (connection.facets.state.value.value == null) connection.facets.load() }
    if (sources.isEmpty() && chosen.isEmpty()) return
    var open by remember { mutableStateOf(false) }
    Box {
        Choice("来源：" + chosen.ifEmpty { "全部" }.take(16), chosen.isNotEmpty()) { open = true }
        DropdownMenu(open, { open = false }, containerColor = Spark.colors.soft) {
            (listOf("") + sources.map { it.name }).forEach { name ->
                DropdownMenuItem({ Text(name.ifEmpty { "全部来源" }) }, { open = false; choose(name) })
            }
        }
    }
}

/** The name of the screen with what can be done from everywhere. */
@Composable
private fun Bar(title: String, connection: Connection, place: Place, back: (() -> Unit)?, more: @Composable () -> Unit = {}) =
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(start = if (back == null) 21.dp else 6.dp, end = 9.dp, top = 8.dp).heightIn(min = 52.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (back != null) BackButton(back)
        Text(title, Modifier.weight(1f).semantics { heading() }, style = if (back == null) Spark.title else Spark.heading, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (back == null) IconButton({ place.open(ShelfFilter(), search = true) }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.search), "搜索", tint = Spark.colors.accent) }
        if (connection.isLocal) IconButton({ place.over = Place.Over.Add }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.add), "收录", tint = Spark.colors.accent) }
        more()
    }

@Composable
private fun SearchField(place: Place, notes: Boolean) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(place.searching) {
        if (place.searching) {
            focus.requestFocus()
            keyboard?.show()
            place.searching = false
        }
    }
    val hint = if (notes) "搜索标题、正文和笔记" else "搜索标题和正文"
    Field(place.search, { place.search = it }, hint, Modifier.focusRequester(focus), hint,
          keyboard = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search), actions = KeyboardActions(onSearch = { keyboard?.hide() }),
          trailing = if (place.search.isEmpty()) null else ({ PlainButton("清除") { place.search = "" } }))
}

@Composable
fun Inset(content: @Composable () -> Unit) = Box(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp, vertical = 8.dp)) { content() }

@Composable
fun SectionTitle(title: String, detail: String = "") =
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = 22.dp, bottom = 6.dp).semantics(mergeDescendants = true) { heading() },
        Arrangement.SpaceBetween) {
        Text(title, Modifier.alignByBaseline(), fontWeight = FontWeight.SemiBold)
        if (detail.isNotEmpty()) Meta(detail, Modifier.alignByBaseline())
    }
