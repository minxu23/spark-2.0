package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.ShelfFacets
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.topicCount
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Where reading stopped, a few articles to begin with, and all others by day. */
@Composable
fun TodayScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered) {
    val look = place.look
    if (look != null) SidePage(connection, place, look, covered) else Today(connection, place, covered)
}

/** A main page with its articles. A search stands in its place until the person ends it. */
@Composable
fun Listing(connection: Connection, place: Place, covered: Boolean, other: (@Composable () -> Unit)? = null, list: @Composable () -> Unit) =
    Panes(connection, place, place.open?.let(connection::page), covered, place::leave, other) {
        val find = place.find
        if (find == null) {
            val look = place.look
            Beside(connection, place, place.tab == Place.Tab.SHELF && look == null, look == null || look == Side.Notes || look == Side.Reports || look == Side.Topics, list)
        } else key(find) { if (find.isForTopics) TopicSearch(connection, place, find, covered) else SearchScreen(connection, place, find, covered) }
    }

@Composable
private fun Today(connection: Connection, place: Place, covered: Boolean) {
    val session = session
    val list = connection.today
    val scope = rememberCoroutineScope()
    val work = remember(connection) { RowWork() }
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val picks by connection.picks.collectAsStateWithLifecycle()
    val later by connection.list(LATER).state.collectAsStateWithLifecycle()
    var resumed by remember(connection) { mutableStateOf<ShelfItem?>(null) }
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val shown by list.state.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val asksLibrary = asksForLibrarySync(session)
    // It may have been read to its end or moved to the trash.
    LaunchedEffect(connection, stamp, changes, shown.items, place.today) {
        resumed = connection.resumed()
        connection.pick()
    }
    LaunchedEffect(connection, stamp) { if (connection.hasFacets) connection.facets.load() }
    LaunchedEffect(list) { if (!list.state.value.loaded) list.reload() }
    val unread = facets.value?.lists?.unread
    val chosen = picks.orEmpty()
    val isDone = chosen.isEmpty() && unread == 0 && (facets.value?.total ?: 0) > 0
    LaunchedEffect(isDone, stamp) { if (isDone) connection.list(LATER).let { if (!it.state.value.loaded || it.isStale) it.reload() } }
    val isEmpty = shown.loaded && shown.items.isEmpty()
    val research = research
    RefreshResearch(research)
    val reviews = research?.state?.collectAsStateWithLifecycle()?.value?.reviews.orEmpty()
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        MainTop("今天") {
            PictureButton(R.drawable.search, "搜索") { place.search() }
            PictureButton(R.drawable.add, "收录") { place.over = Place.Over.Add }
        }
        Rows(connection, list, place, place.todayRows, Modifier.weight(1f), today = true, work = work, covered = covered, head = "status", without = remember(chosen) { chosen.mapTo(HashSet()) { it.item.key } }, reload = {
            // Goes on by itself when the person leaves the page.
            session.work { session.subscriptions?.check() }
            list.reload()
            connection.refreshGuests()
            research?.load()
        }, empty = { if (!isEmpty) Note("还没有资料。", "重新读取") { scope.launch { list.reload() } } }, show = { place.today = it.key }) {
            item("status") { Status(connection, place, if (isEmpty) "暂无资料" else unread?.let { if (it > 0) "$it 篇未读" else "全部已读" }) }
            if (asksLibrary) item("sync") { Inset { LibrarySyncQuestion(session) } }
            if (isEmpty) {
                item("begin") { SectionTitle("开始") }
                item("begin feed") { Entry("添加订阅", R.drawable.feed) { place.want = Place.Want.FEED; place.over = Place.Over.Feeds } }
                item("begin link") { Entry("粘贴链接", R.drawable.link) { place.want = Place.Want.LINK; place.over = Place.Over.Add } }
                item("begin note") { Entry("新建随手记", R.drawable.pen) { place.want = Place.Want.NOTE; place.over = Place.Over.Add } }
            }
            resumed?.let { item ->
                item("resumed title") { SectionTitle("继续阅读") }
                item("resumed") { Resumed(connection, item) { place.today = item.key } }
            }
            // The column beside the page has them.
            if (chosen.isNotEmpty() && !(place.shape.isInner && (place.aside || place.shape.isHalf))) {
                item("picks") { SectionTitle("推荐") { if ((unread ?: 0) > 3) PlainLink("换一批") { scope.launch { connection.pick(others = true) } } } }
                items(chosen, { "pick ${it.item.key}" }) { pick -> ItemRow(connection, pick.item, Listed(reason = pick.reason), work, place) { place.today = pick.item.key } }
            }
            if (reviews.isNotEmpty()) {
                item("reviews") { SectionTitle("研究复核") }
                items(reviews, { "review ${it.first.id}" }) { (project, due) -> ReviewRow(project.name, due, project.reviews.size) { place.look(Side.Judgement(project.id, due.id)) } }
            }
            if (isDone && later.items.isNotEmpty()) {
                item("later title") { SectionTitle("稍后再读") { PlainLink("全部") { place.open(LATER) } } }
                items(later.items.take(3), { "later ${it.key}" }) { ItemRow(connection, it, work = work, place = place) { place.today = it.key } }
            }
        }
    }
}

private val LATER = ShelfFilter(list = ShelfFilter.Collected.LATER)

/** One line below the title, so that nothing moves when it changes: what keeps Spark from working, what it does, or how much there is to read. */
@Composable
private fun Status(connection: Connection, place: Place, count: String?) {
    val app = LocalContext.current.applicationContext as SparkApp
    val session = app.session
    val isOnline by app.isOnline.collectAsStateWithLifecycle()
    val feeds = session.subscriptions
    val episodes = session.episodes
    val service by session.connection.collectAsStateWithLifecycle()
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val lost by session.restoreProblem.collectAsStateWithLifecycle()
    val notice by session.notice.collectAsStateWithLifecycle()
    // Read again whenever the connection changes.
    val guests = remember(service, connection.changes.collectAsStateWithLifecycle().value) { connection.guests }
    val there = guests?.state?.collectAsStateWithLifecycle()?.value
    LaunchedEffect(feeds) { feeds?.open() }
    val feed = feeds?.state?.collectAsStateWithLifecycle()?.value
    val work = episodes?.state?.collectAsStateWithLifecycle()?.value
    val jobs = { place.over = Place.Over.Jobs }
    val news = { place.over = Place.Over.Feeds }
    val mine = { place.tab = Place.Tab.MINE }
    val now = java.time.LocalDate.now()
    val line: Triple<String, Color, (() -> Unit)?> = when {
        !isOnline -> Triple("离线" + (feed?.lastChecked?.let { "，更新于 " + if (isToday(it)) timeText(it) else shortDay(it) } ?: ""), Spark.colors.warm, null)
        work?.problem != null || work?.halt != null -> Triple((work.problem ?: work.halt).orEmpty(), Spark.colors.warm, jobs)
        feed?.problem != null -> Triple(feed.problem.orEmpty(), Spark.colors.warm, news)
        there?.problem != null -> Triple("连不上 ${guests.name}", Spark.colors.warm, mine)
        service == null && lost != null -> Triple("连不上之前的服务", Spark.colors.warm, mine)
        service == null && notice != null -> Triple("与服务的连接已结束", Spark.colors.warm, mine)
        restoring -> Triple("正在连接服务", Spark.colors.accent, mine)
        there != null && there.loading && there.last == null -> Triple("正在读取 ${guests.name}", Spark.colors.accent, mine)
        work != null && work.running != null -> Triple("正在整理 ${work.open.size} 篇", Spark.colors.accent, jobs)
        feed?.progress != null -> Triple("正在检查订阅，${feed.progress!!.done}/${feed.progress!!.total}", Spark.colors.accent, news)
        work != null && work.open.isNotEmpty() -> Triple("${work.open.size} 篇等待整理", Spark.colors.accent, jobs)
        else -> Triple("${now.monthValue} 月 ${now.dayOfMonth} 日" + (count?.let { "，$it" } ?: ""), Spark.colors.muted, null)
    }
    val (words, color, open) = line
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().then(if (open == null) Modifier else Modifier.clickable(role = Role.Button, onClick = open)).heightIn(min = 44.dp).padding(horizontal = 21.dp),
        Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        Text(words, Modifier.weight(1f, fill = false), color, style = Spark.status, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (open != null) Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), color)
    }
}

/** The article that was not read to its end. Its line shows how far. */
@Composable
private fun Resumed(connection: Connection, item: ShelfItem, show: () -> Unit) {
    val part = connection.part(item)
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = show).padding(horizontal = 21.dp).padding(top = 4.dp)
               .semantics(mergeDescendants = true) { stateDescription = "已读 ${(part * 100).toInt()}%" }) {
        Text(item.title, style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 4, overflow = TextOverflow.Ellipsis)
        Box(Modifier.padding(top = 13.dp).fillMaxWidth().height(3.dp).clip(CircleShape).background(Spark.colors.rule)) {
            Box(Modifier.fillMaxWidth(part.coerceIn(0f, 1f)).height(3.dp).background(Spark.colors.control, CircleShape))
        }
    }
}

/** The overview of the shelf, one of its parts, and the article. */
@Composable
fun ShelfScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered, talk(place, covered)) {
    val part = place.part
    val look = place.look
    if (look != null) SidePage(connection, place, look, covered) else if (part == null && connection.hasFacets) Overview(connection, place) else Part(connection, place, part ?: ShelfFilter(), covered)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Overview(connection: Connection, place: Place) {
    val session = session
    val state by connection.facets.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    LaunchedEffect(connection, stamp) { connection.facets.load() }
    val square = publicSquare
    val research = research
    RefreshResearch(research)
    val projects = research?.state?.collectAsStateWithLifecycle()?.value
    var pulled by remember { mutableStateOf(false) }
    val facets = state.value
    var topics by remember { mutableStateOf(0) }
    LaunchedEffect(connection, stamp) { topics = connection.topicCount() }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        MainTop("书架") { PictureButton(R.drawable.add, "收录") { place.over = Place.Over.Add } }
        PullToRefreshBox(pulled, {
            pulled = true
            scope.launch { try { connection.facets.load(); connection.refreshGuests(); research?.load() } finally { pulled = false } }
        }, Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize(), place.shelfRows, contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
                item("search") { SearchButton { place.search() } }
                state.problem?.let { item { Inset { Note(it, "重试") { scope.launch { connection.facets.load() } } } } }
                if (facets != null) {
                    facets.lists?.takeIf { connection.hasLists }?.let { lists ->
                        item("tiles") {
                            fun tile(icon: Int, list: ShelfFilter.Collected, count: Int) = Tile(icon, ShelfFilter(list = list).title, count) { place.open(ShelfFilter(list = list)) }
                            Tiles(listOfNotNull(tile(R.drawable.star, ShelfFilter.Collected.STARRED, lists.starred), tile(R.drawable.later, ShelfFilter.Collected.LATER, lists.later),
                                                Tile(R.drawable.notes, "读书笔记", lists.notes) { place.look(Side.Notes) }, tile(R.drawable.people, ShelfFilter.Collected.SHARED, lists.shared).takeIf { it.count > 0 },
                                                projects?.let { Tile(R.drawable.review_claims, "研究项目", it.projects?.size ?: 0, isDue = it.reviews.isNotEmpty()) { place.look(Side.Projects) } },
                                                Tile(R.drawable.review_topic, "主题", topics) { place.look(Side.Topics) }))
                        }
                    }
                    item("categories") { SectionTitle("分类") { Meta("共 ${facets.total} 篇") } }
                    val counts = facets.categories.associateBy { it.name }
                    // The seven of the shelf always stand at the same place. Others come only when there is something in them.
                    val others = facets.categories.filter { it.name !in ShelfFilter.CATEGORIES }.sortedBy { it.name.isEmpty() }
                    items(ShelfFilter.CATEGORIES + others.map { it.name }, { "category $it" }) { name ->
                        val filter = ShelfFilter(category = name.ifEmpty { ShelfFilter.UNCATEGORIZED })
                        val count = counts[name]
                        val unread = count?.unread ?: 0
                        Entry(filter.title, detail = if (unread > 0) "$unread 篇未读" else if (count == null) "无" else "${count.count} 篇") { place.open(filter) }
                    }
                }
                item("all") { Entry("全部资料", detail = facets?.let { "${it.total} 篇" }.orEmpty()) { place.open(ShelfFilter()) } }
                if (square != null) item("public") { Entry("公共订阅与广场") { place.look(Side.Public.LATEST) } }
                if (session.episodes != null) item("tidy") { Entry("整理资料库") { place.tidy() } }
                item("trash") { Entry("废纸篓") { place.over = Place.Over.Trash } }
            }
            if (state.loading && facets == null) Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
    }
}

/** Looks like the field that it opens. */
@Composable
fun SearchButton(title: String = "搜索", icon: Int = R.drawable.search, open: () -> Unit) = Row(
    Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 9.dp).clip(CircleShape).background(Spark.colors.side).clickable(role = Role.Button, onClick = open).heightIn(min = 48.dp).padding(horizontal = 16.dp),
    Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    Icon(painterResource(icon), null, Modifier.size(19.dp), Spark.colors.muted)
    Text(title, color = Spark.colors.muted)
}

private class Tile(val icon: Int, val title: String, val count: Int, /** Something in it waits for the person. */ val isDue: Boolean = false, val open: () -> Unit)

@Composable
private fun Tiles(all: List<Tile>) = Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 14.dp), Arrangement.spacedBy(10.dp)) {
    // Large letters need the whole width.
    val columns = if (LocalDensity.current.fontScale > 1.3f) 1 else 2
    all.chunked(columns).forEach { row ->
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(10.dp)) {
            row.forEach { tile ->
                Row(Modifier.weight(1f).clip(RoundedCornerShape(16.dp)).background(Spark.colors.soft).clickable(role = Role.Button, onClick = tile.open).heightIn(min = 56.dp).padding(horizontal = 14.dp),
                    Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                    Icon(painterResource(tile.icon), null, Modifier.size(21.dp), Spark.colors.accent)
                    Text(tile.title, Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
                    if (tile.isDue) Box(Modifier.size(7.dp).background(Spark.colors.accent, CircleShape).semantics { contentDescription = "有到期的复核" })
                    Text("${tile.count}", color = Spark.colors.muted, style = Spark.status)
                }
            }
            if (row.size < columns) Spacer(Modifier.weight(1f))
        }
    }
}

/** One line that leads to another page. */
@Composable
fun Entry(title: String, icon: Int? = null, detail: String = "", /** What it is, below its name. */ about: String = "", open: () -> Unit) =
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = 21.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 54.dp), Arrangement.spacedBy(11.dp), Alignment.CenterVertically) {
            if (icon != null) Icon(painterResource(icon), null, Modifier.size(20.dp), Spark.colors.accent)
            Column(Modifier.weight(1f).padding(vertical = if (about.isEmpty()) 0.dp else 9.dp), Arrangement.spacedBy(2.dp)) {
                Text(title, style = Spark.row, fontWeight = FontWeight.Medium)
                if (about.isNotEmpty()) Meta(about)
            }
            if (detail.isNotEmpty()) Text(detail, color = Spark.colors.muted, style = Spark.status)
            Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.muted)
        }
        HorizontalDivider(color = Spark.colors.rule)
    }

private val COLLECTED = listOf(ShelfFilter.Collected.STARRED, ShelfFilter.Collected.LATER, ShelfFilter.Collected.SHARED)

/** The parts of the shelf that stand beside [part]. */
private fun siblings(part: ShelfFilter, connection: Connection, place: Place, /** Something is shared with the person. */ hasShared: Boolean): List<Sibling> {
    val all = when {
        part.source.isNotEmpty() || part.fold != null -> emptyList()
        part.list in COLLECTED -> COLLECTED.filter { it != ShelfFilter.Collected.SHARED || hasShared || part.list == it }.map { ShelfFilter(list = it) }
        part.category in ShelfFilter.CATEGORIES && connection.hasFacets -> ShelfFilter.CATEGORIES.map { ShelfFilter(category = it) }
        else -> emptyList()
    }
    return all.map { one -> Sibling(one.title, one == part) { if (one != part) place.open(one) } }
}

@Composable
private fun Part(connection: Connection, place: Place, part: ShelfFilter, covered: Boolean) {
    val list = connection.list(part)
    val state by list.state.collectAsStateWithLifecycle()
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val rows = place.rows(part)
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val order = look.shelfOrder
    val work = remember(list) { RowWork() }
    BackHandler(!covered && connection.hasFacets) { place.open(null) }
    LaunchedEffect(connection, stamp) { if (connection.hasFacets) connection.facets.load() }
    LaunchedEffect(list, order) {
        if (list.answers("", order)) {
            if (list.isStale) list.reload()
            return@LaunchedEffect
        }
        list.reload("", order = order)
        rows.scrollToItem(0)
    }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        val search: @Composable () -> Unit = { PictureButton(R.drawable.search, "搜索") { place.search(part) } }
        if (connection.hasFacets) key(part.source.isEmpty()) { SubTop(part.title, { place.open(null) }, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0), search) } else MainTop("书架", search)
        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(if (state.filter == part) facets.value?.let { count(part, it) }.orEmpty() else "", color = Spark.colors.muted, style = Spark.status)
            ListMenu(connection, list, place, work)
        }
        Rows(connection, list, place, rows, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(""); connection.refreshGuests() }, empty = {
            when {
                state.filter.list == ShelfFilter.Collected.UNREAD -> Note("没有未读的文章。")
                part == ShelfFilter() -> Note("资料库还是空的。", "收录第一篇") { place.over = Place.Over.Add }
                else -> Note("这里还没有资料。")
            }
        }, show = { place.shelf = it.key })
    }
}

/** How much there is in one part, as the overview says it. */
private fun count(part: ShelfFilter, facets: ShelfFacets): String? {
    val lists = facets.lists
    return when {
        part.fold != null -> return facets.groups.firstOrNull { it.name == part.fold?.id }?.let { "${it.count} 篇" + if ((it.unread ?: 0) > 0) "，${it.unread} 篇未读" else "" }
        part.source.isNotEmpty() -> facets.sources.firstOrNull { it.name == part.source }?.count
        part.category.isNotEmpty() -> facets.categories.firstOrNull { it.name == part.category || it.name.isEmpty() && part.category == ShelfFilter.UNCATEGORIZED }?.let { one ->
            return "${one.count} 篇" + if ((one.unread ?: 0) > 0) "，${one.unread} 篇未读" else ""
        }
        part.list == ShelfFilter.Collected.STARRED -> lists?.starred
        part.list == ShelfFilter.Collected.LATER -> lists?.later
        part.list == ShelfFilter.Collected.NOTES -> lists?.notes
        part.list == ShelfFilter.Collected.SHARED -> lists?.shared
        else -> return "${facets.total} 篇" + if ((lists?.unread ?: 0) > 0) "，${lists?.unread} 篇未读" else ""
    }?.let { "$it 篇" }
}

/** Searches one part of the library or all of it. */
@Composable
private fun SearchScreen(connection: Connection, place: Place, find: Place.Find, covered: Boolean) {
    val list = connection.search(find.scope, place.tab.name)
    val state by list.state.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val work = remember(list) { RowWork() }
    val words = find.words.trim()
    var opened by remember { mutableStateOf<List<ShelfItem>>(emptyList()) }
    BackHandler(!covered) { place.endSearch() }
    LaunchedEffect(connection, changes) { opened = connection.opened() }
    LaunchedEffect(list, words) {
        if (words.isEmpty() || list.answers(words) && !list.isStale) return@LaunchedEffect
        val isOther = words != list.state.value.query
        if (isOther) delay(300)
        list.reload(words)
        if (isOther) find.rows.scrollToItem(0)
    }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        SearchField(find) { place.endSearch() }
        if (words.isEmpty()) LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
            if (opened.isNotEmpty()) item("opened") { SectionTitle("最近打开") }
            items(opened, { "opened ${it.key}" }) { ItemRow(connection, it, place = place) { place.show(it.key) } }
            if (look.searches.isNotEmpty()) {
                item("searches") { SectionTitle("最近搜索") { PlainLink("清除") { look.forgetSearches() } } }
                items(look.searches, { "search $it" }) { Entry(it) { find.words = it } }
            }
        } else if (state.query != words && !state.loaded) Box(Modifier.fillMaxWidth().padding(top = 40.dp), Alignment.TopCenter) { state.problem?.let { Inset { Note(it, "重试") { scope.launch { list.reload(words) } } } } ?: Working("正在搜索…") }
        else Rows(connection, list, place, find.rows, Modifier.weight(1f), today = false, work = work, covered = covered, head = "found", reload = { list.reload(words) }, empty = {
            Note("没有结果。已搜索标题、正文、划线和笔记。")
        }, show = {
            look.searched(state.query)
            place.open = it.key
        }, below = {
            if (find.scope != ShelfFilter()) item("wider") { Entry("搜索全部资料") { find.scope = ShelfFilter() } }
        }) {
            item("found") {
                SectionTitle(if (state.items.isEmpty()) "" else "${state.items.size} 篇" + if (state.hasMore || state.isCut) "以上" else "") {
                    if (!state.loading && changes != state.change) PlainLink("资料库有变化，重新搜索") { scope.launch { list.reload() } }
                }
            }
        }
    }
}

@Composable
fun SearchField(find: Place.Find, end: () -> Unit) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(find) {
        if (!find.isNew) return@LaunchedEffect
        find.isNew = false
        focus.requestFocus()
        keyboard?.show()
    }
    val hint = if (find.isForTopics) "搜索主题" else "搜索" + if (find.scope == ShelfFilter(category = "报告")) "复盘报告" else if (find.scope == ShelfFilter()) "" else find.scope.title.let { if (it[0] < '\u0080') " $it" else it }
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp, vertical = 6.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            Field(find.words, { find.words = it }, hint, Modifier.focusRequester(focus), hint, ground = Spark.colors.side, shape = CircleShape,
                  keyboard = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search), actions = KeyboardActions(onSearch = { keyboard?.hide() }),
                  leading = { Icon(painterResource(R.drawable.search), null, Modifier.size(19.dp), Spark.colors.muted) },
                  trailing = if (find.words.isEmpty()) null else ({ IconButton({ find.words = "" }) { Icon(painterResource(R.drawable.clear), "清空", Modifier.size(18.dp), Spark.colors.muted) } }))
        }
        PlainLink("取消", end)
    }
}

/** Blue words that do something, beside a title. */
@Composable
fun PlainLink(text: String, run: () -> Unit) =
    Box(Modifier.clickable(role = Role.Button, onClick = run).heightIn(min = 48.dp), Alignment.CenterEnd) { Text(text, color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.SemiBold) }

@Composable
fun Choice(title: String, on: Boolean, choose: () -> Unit) =
    Box(Modifier.heightIn(min = 48.dp).selectable(on, role = Role.Tab, onClick = choose).padding(vertical = 5.dp).chip(on).heightIn(min = 38.dp).padding(horizontal = 14.dp), Alignment.Center) {
        Text(title, color = if (on) Spark.colors.accent else Spark.colors.ink, style = Spark.note, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
    }

/** A small round button. */
@Composable
fun Pill(title: String, name: String = title, run: () -> Unit) =
    Box(Modifier.clickable(role = Role.Button, onClick = run).heightIn(min = 48.dp).semantics { contentDescription = name }, Alignment.Center) {
        Box(Modifier.chip(true).heightIn(min = 38.dp).padding(horizontal = 16.dp), Alignment.Center) { Text(title, color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.SemiBold) }
    }

@Composable
fun Inset(content: @Composable () -> Unit) = Box(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp, vertical = 8.dp)) { content() }

@Composable
fun SectionTitle(title: String, end: @Composable () -> Unit = {}) =
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 14.dp).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Text(title, Modifier.semantics { heading() }, style = Spark.heading)
        end()
    }
