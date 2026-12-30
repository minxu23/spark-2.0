package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.ShelfFacets
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Where reading stopped, a few articles to begin with, and all others by day. */
@Composable
fun TodayScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered, talk(place, covered)) {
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
            val shelf = place.tab == Place.Tab.SHELF && look == null
            Beside(connection, place, shelf, list)
        } else key(find) { if (find.isForTopics) TopicSearch(connection, place, find, covered) else SearchScreen(connection, place, find, covered) }
    }

/** One line below the title, so that nothing moves when it changes: what keeps Spark from working, what it does, or how much there is to read. */
@Composable
fun Status(connection: Connection, place: Place, count: String?, hasBrief: Boolean = false) {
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
    val choice = episodes?.assistant?.state?.collectAsStateWithLifecycle()?.value
    // The brief is not a programme, and it has words of its own below.
    val programmes = work?.open.orEmpty().filter { !it.isBrief }
    val brief = if (hasBrief || !connection.isLocal || work == null || choice == null) null else episodes.briefStatus(work, choice)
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
        work?.running != null && programmes.isNotEmpty() -> Triple("正在整理${programmes.size}篇", Spark.colors.accent, jobs)
        feed?.progress != null -> Triple("正在检查订阅，${feed.progress!!.done}/${feed.progress!!.total}", Spark.colors.accent, news)
        programmes.isNotEmpty() -> Triple("${programmes.size}篇等待整理", Spark.colors.accent, jobs)
        brief == Episodes.BriefStatus.Writing -> Triple("正在写今日简报", Spark.colors.accent, jobs)
        brief is Episodes.BriefStatus.Waiting -> Triple("简报稍后再写，${brief.why}", Spark.colors.muted, jobs)
        brief is Episodes.BriefStatus.Failed -> Triple("简报没写成，${brief.why}", Spark.colors.warm, jobs)
        brief == Episodes.BriefStatus.NeedsModel -> Triple("选一个模型，才能写今日简报", Spark.colors.muted, { place.over = Place.Over.Assistant() })
        else -> Triple("${now.monthValue}月${now.dayOfMonth}日，${now.format(WEEKDAY)}" + (count?.let { " | $it" } ?: ""), Spark.colors.muted, null)
    }
    val (words, color, open) = line
    // On the blue all words are white. One that tells of trouble has a sign before it.
    val isTrouble = color == Spark.colors.warm
    val shown = if (isTrouble) color else Spark.colors.muted
    Row(Modifier.fillMaxWidth().then(if (open == null) Modifier else Modifier.clickable(role = Role.Button, onClick = open)).heightIn(min = 30.dp),
        Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        Text((if (isTrouble) "⚠ " else "") + words, Modifier.weight(1f, fill = false), shown, style = Spark.status, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (open != null) Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), shown)
    }
}

private val WEEKDAY = java.time.format.DateTimeFormatter.ofPattern("EEEE", java.util.Locale.CHINA)

/** The overview of the shelf, one of its parts, and the article. */
@Composable
fun ShelfScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered, talk(place, covered)) {
    val part = place.part
    val look = place.look
    if (look != null) SidePage(connection, place, look, covered) else if (part == null && connection.hasFacets) ShelfOverview(connection, place, covered) else Part(connection, place, part ?: ShelfFilter(), covered)
}

/** Looks like the field that it opens. */
@Composable
fun SearchButton(title: String = "搜索", icon: Int = R.drawable.search, open: () -> Unit) = Row(
    Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 9.dp).clip(CircleShape).background(Spark.colors.side).clickable(role = Role.Button, onClick = open).heightIn(min = 48.dp).padding(horizontal = 16.dp),
    Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    Icon(painterResource(icon), null, Modifier.size(19.dp), Spark.colors.muted)
    Text(title, color = Spark.colors.muted)
}

/** One line that leads to another page. */
@Composable
fun Entry(title: String, icon: Int? = null, detail: String = "", /** What it is, below its name. */ about: String = "", overview: Boolean = false, open: () -> Unit) =
    Column(Modifier.widthIn(max = if (overview) Blue.widest else 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = if (overview) Blue.margin else 21.dp)) {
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

/** The categories that stand as buttons on the shelf: what they hold is gathered by event or programme. */
internal val GATHERED = listOf("会议", "播客")
internal val ShelfFilter.mediaDirectory: String?
    get() = category.takeIf { it in GATHERED && this == ShelfFilter(category = it) }
/** The categories as the card of the shelf lists them, under 「稍后再读」. */
internal val LISTED = listOf("随手记", "剪藏", "论文", "信息", "报告", "简报")

/** The parts of the shelf that stand beside [part]. */
private fun siblings(part: ShelfFilter, connection: Connection, place: Place, /** Something is shared with the person. */ hasShared: Boolean): List<Sibling> {
    // The buttons of the shelf are one group, and what its card of categories lists is the other.
    val joined = listOfNotNull(ShelfFilter.Collected.CLOUD.takeIf { connection.guests != null || part.list == it },
                               ShelfFilter.Collected.SHARED.takeIf { hasShared || part.list == it })
    val buttons = listOf(ShelfFilter(list = ShelfFilter.Collected.STARRED)) + GATHERED.map { ShelfFilter(category = it) } + joined.map { ShelfFilter(list = it) }
    val listed = listOfNotNull(ShelfFilter(list = ShelfFilter.Collected.LATER).takeIf { connection.hasLists }) + LISTED.map { ShelfFilter(category = it) }
    val all = when {
        part.source.isNotEmpty() || part.fold != null -> emptyList()
        part in buttons -> buttons.filter { it.category.isEmpty() || connection.hasFacets }
        part in listed && connection.hasFacets -> listed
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
    if (part.list == ShelfFilter.Collected.CLOUD) return CloudPage(connection, place, covered, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0))
    // Meetings and programmes stand as such, not every text by itself. Only the library of this phone has all of them at once.
    val gathered = part.mediaDirectory.takeIf { connection.isLocal }
    val archive = gathered != null && place.picks["media.archive"] == gathered
    val back = { if (archive) place.picks.remove("media.archive") else place.open(null); Unit }
    if (gathered != null && !archive) return GatheredPages(connection, place, gathered, covered) {
        SubTop(part.title, { place.open(null) }, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0)) { PictureButton(R.drawable.search, "搜索") { place.search(part) } }
    }
    BackHandler(!covered && connection.hasFacets, onBack = back)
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
        if (archive) SubTop("全部资料", back, end = search)
        else if (connection.hasFacets) key(part.source.isEmpty()) { SubTop(part.title, { place.open(null) }, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0), search) } else MainTop("书架", search)
        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(if (state.filter == part) facets.value?.let { count(part, it) }.orEmpty() else "", color = Spark.colors.muted, style = Spark.status)
            ListMenu(connection, list, place, work, rows)
        }
        Rows(connection, list, place, rows, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(""); connection.refreshGuests() }, groupByDay = look.shelfByDay, empty = {
            when {
                state.filter.list == ShelfFilter.Collected.UNREAD -> Note("没有未读的文章。")
                part == ShelfFilter() -> Note("资料库还是空的。", "收录第一篇") { place.over = Place.Over.Add }
                else -> Note("这里还没有资料。")
            }
        }, show = { place.shelf = it.key }, above = {
            if (!connection.isLocal) item("offline shelf") { ShelfOfflineEntry(connection, place, unavailable = state.problem != null) }
        })
    }
}

/** How much there is in one part, as the overview says it. */
private fun count(part: ShelfFilter, facets: ShelfFacets): String? {
    val lists = facets.lists
    return when {
        part.fold != null -> return facets.groups.firstOrNull { it.name == part.fold?.id }?.let { "${it.count}篇" + if ((it.unread ?: 0) > 0) "，${it.unread}篇未读" else "" }
        part.source.isNotEmpty() -> facets.sources.firstOrNull { it.name == part.source }?.count
        part.category.isNotEmpty() -> facets.categories.firstOrNull { it.name == part.category || it.name.isEmpty() && part.category == ShelfFilter.UNCATEGORIZED }?.let { one ->
            return "${one.count}篇" + if ((one.unread ?: 0) > 0) "，${one.unread}篇未读" else ""
        }
        part.list == ShelfFilter.Collected.STARRED -> lists?.starred
        part.list == ShelfFilter.Collected.LATER -> lists?.later
        part.list == ShelfFilter.Collected.NOTES -> lists?.notes
        part.list == ShelfFilter.Collected.SHARED -> lists?.shared
        else -> return "${facets.total}篇" + if ((lists?.unread ?: 0) > 0) "，${lists?.unread}篇未读" else ""
    }?.let { "${it}篇" }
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
                SectionTitle(if (state.items.isEmpty()) "" else "${state.items.size}篇" + if (state.hasMore || state.isCut) "以上" else "") {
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
        SearchCapsule(find.words, { find.words = it }, hint, Modifier.weight(1f).focusRequester(focus))
        PlainLink("取消", end)
    }
}

@Composable
internal fun SearchCapsule(words: String, change: (String) -> Unit, hint: String, modifier: Modifier = Modifier) {
    val keyboard = LocalSoftwareKeyboardController.current
    BasicTextField(
        value = words, onValueChange = change,
        modifier = modifier.semantics { contentDescription = hint },
        singleLine = true, textStyle = Spark.body.copy(color = Spark.colors.ink),
        cursorBrush = SolidColor(Spark.colors.accent),
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
        keyboardActions = KeyboardActions(onSearch = { keyboard?.hide() }),
    ) { input ->
        val empty = words.isEmpty()
        Row(Modifier.fillMaxWidth().clip(CircleShape).background(Spark.colors.side)
            .heightIn(min = Blue.BAR.dp).padding(start = 16.dp, end = if (empty) 16.dp else 0.dp),
            Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.search), null, Modifier.size(21.dp), Spark.colors.muted)
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                if (empty) Text(hint, color = Spark.colors.muted, style = Spark.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                input()
            }
            if (!empty) IconButton({ change("") }) {
                Icon(painterResource(R.drawable.clear), "清空", Modifier.size(18.dp), Spark.colors.muted)
            }
        }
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
